import AVFoundation
import AudioToolbox
import CoreAudio
import Observation
import OpenRecordCore

@MainActor
@Observable
final class MicrophoneMonitor {
    private(set) var level = 0.0
    private(set) var isRunning = false
    private(set) var error: String?

    @ObservationIgnored private var engine: AVAudioEngine?

    func start(microphoneID: String?) async {
        stop()
        error = nil
        if AVCaptureDevice.authorizationStatus(for: .audio) != .authorized,
           !(await AVCaptureDevice.requestAccess(for: .audio)) {
            error = RecorderError.microphoneDenied.localizedDescription
            return
        }
        do {
            let engine = AVAudioEngine()
            let input = engine.inputNode
            if let microphoneID {
                guard let deviceID = Self.audioDeviceID(uniqueID: microphoneID),
                      let audioUnit = input.audioUnit else {
                    throw RecorderError.microphoneNotFound
                }
                var selectedDeviceID = deviceID
                let status = AudioUnitSetProperty(
                    audioUnit,
                    kAudioOutputUnitProperty_CurrentDevice,
                    kAudioUnitScope_Global,
                    0,
                    &selectedDeviceID,
                    UInt32(MemoryLayout<AudioDeviceID>.size)
                )
                guard status == noErr else { throw RecorderError.microphoneNotFound }
            }

            let format = input.outputFormat(forBus: 0)
            let updateLevel: @Sendable (Double) -> Void = { [weak self] normalized in
                Task { @MainActor [weak self] in self?.level = normalized }
            }
            input.installTap(
                onBus: 0,
                bufferSize: 1024,
                format: format,
                block: Self.makeAudioTap(updateLevel: updateLevel)
            )
            try engine.start()
            self.engine = engine
            isRunning = true
        } catch {
            self.error = error.localizedDescription
            stop()
        }
    }

    func stop() {
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        engine = nil
        isRunning = false
        level = 0
    }

    private static func audioDeviceID(uniqueID: String) -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr,
              size > 0 else { return nil }
        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var devices = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &devices) == noErr
        else { return nil }

        for device in devices {
            var uidAddress = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyDeviceUID,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var uid: CFString?
            var uidSize = UInt32(MemoryLayout<CFString?>.size)
            let status = withUnsafeMutablePointer(to: &uid) { pointer in
                AudioObjectGetPropertyData(device, &uidAddress, 0, nil, &uidSize, UnsafeMutableRawPointer(pointer))
            }
            guard status == noErr, let uid else { continue }
            if (uid as String) == uniqueID { return device }
        }
        return nil
    }

    private nonisolated static func makeAudioTap(
        updateLevel: @escaping @Sendable (Double) -> Void
    ) -> AVAudioNodeTapBlock {
        { buffer, _ in
            guard let channels = buffer.floatChannelData, buffer.frameLength > 0 else { return }
            let frames = Int(buffer.frameLength)
            let channelCount = Int(buffer.format.channelCount)
            var sum: Float = 0
            for channel in 0..<channelCount {
                for frame in 0..<frames {
                    let sample = channels[channel][frame]
                    sum += sample * sample
                }
            }
            let rms = sqrt(sum / Float(frames * channelCount))
            let db = 20 * log10(max(rms, 0.000_001))
            updateLevel(min(1, max(0, Double((db + 55) / 55))))
        }
    }
}
