import AVFoundation
import AppKit
import ScreenCaptureKit
import Synchronization
import os

public struct DisplayOption: Sendable, Hashable, Identifiable {
    public let id: CGDirectDisplayID
    public let name: String
    public let pixelWidth: Int
    public let pixelHeight: Int
}

public struct MicrophoneOption: Sendable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public let isDefault: Bool
}

public enum RecorderError: LocalizedError {
    case screenRecordingDenied
    case microphoneDenied
    case microphoneNotFound
    case displayNotFound
    case alreadyRecording
    case notRecording
    case startTimedOut
    case stopTimedOut
    case interrupted

    public var errorDescription: String? {
        switch self {
        case .screenRecordingDenied:
            "OpenRecord needs Screen Recording permission (System Settings › Privacy & Security › Screen & System Audio Recording)."
        case .microphoneDenied:
            "OpenRecord needs Microphone permission (System Settings › Privacy & Security › Microphone)."
        case .microphoneNotFound: "The selected microphone is unavailable. Choose another input and try again."
        case .displayNotFound: "That display is no longer connected."
        case .alreadyRecording: "A recording is already in progress."
        case .notRecording: "No recording is in progress."
        case .startTimedOut: "Screen capture didn't start within 5 seconds."
        case .stopTimedOut: "Screen capture didn't finish within 10 seconds."
        case .interrupted: "OpenRecord stopped before this recording finished; the file may be incomplete."
        }
    }
}

/// Records one display plus the selected microphone into a single MP4 using ScreenCaptureKit.
public final class ScreenRecorder: NSObject, Sendable {
    private static let log = Logger(subsystem: "io.github.dorukgunes.openrecord", category: "recorder")
    public struct Started: Sendable {
        public let display: DisplayOption
        public let microphone: String?
    }

    // SCStream isn't annotated Sendable, but ScreenCaptureKit drives it from arbitrary queues itself.
    private struct Session: @unchecked Sendable {
        var stream: SCStream
        var started = Completion()
        var finished = Completion()
    }

    private let session = Mutex<Session?>(nil)
    private let onUnexpectedStop: @Sendable (Error) -> Void

    /// `onUnexpectedStop` fires when capture ends without `stop()`, e.g. the display was unplugged.
    public init(onUnexpectedStop: @escaping @Sendable (Error) -> Void = { _ in }) {
        self.onUnexpectedStop = onUnexpectedStop
    }

    /// Reads NSScreen rather than ScreenCaptureKit so listing displays never triggers the permission prompt.
    @MainActor
    public static func availableDisplays() -> [DisplayOption] {
        NSScreen.screens.compactMap { screen in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
                return nil
            }
            return DisplayOption(
                id: number.uint32Value,
                name: screen.localizedName,
                pixelWidth: Int(screen.frame.width * screen.backingScaleFactor),
                pixelHeight: Int(screen.frame.height * screen.backingScaleFactor)
            )
        }
    }

    @MainActor
    public static func availableMicrophones() -> [MicrophoneOption] {
        let defaultID = AVCaptureDevice.default(for: .audio)?.uniqueID
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.microphone, .external],
            mediaType: .audio,
            position: .unspecified
        )
        return discovery.devices.map {
            MicrophoneOption(id: $0.uniqueID, name: $0.localizedName, isDefault: $0.uniqueID == defaultID)
        }
    }

    @MainActor
    public func start(
        display displayID: CGDirectDisplayID,
        to url: URL,
        sourceRect: CGRect? = nil,
        microphoneID: String? = nil,
        captureMicrophone: Bool = true
    ) async throws -> Started {
        guard session.withLock({ $0 == nil }) else { throw RecorderError.alreadyRecording }
        let microphone = try await prepareForCapture(microphoneID: microphoneID, captureMicrophone: captureMicrophone)
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == displayID }),
              let option = Self.availableDisplays().first(where: { $0.id == displayID })
        else { throw RecorderError.displayNotFound }

        let ownApp = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        let filter = SCContentFilter(display: display, excludingApplications: ownApp, exceptingWindows: [])

        let config = SCStreamConfiguration()
        let scale = CGFloat(option.pixelWidth) / display.frame.width
        if let sourceRect {
            let bounds = CGRect(origin: .zero, size: display.frame.size)
            let crop = sourceRect.standardized.intersection(bounds)
            guard !crop.isNull, crop.width >= 32, crop.height >= 32 else { throw RecorderError.displayNotFound }
            config.sourceRect = crop
            config.width = Int((crop.width * scale).rounded())
            config.height = Int((crop.height * scale).rounded())
        } else {
            config.width = option.pixelWidth
            config.height = option.pixelHeight
        }
        config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        config.showsCursor = true
        config.capturesAudio = false
        config.captureMicrophone = microphone != nil
        config.microphoneCaptureDeviceID = microphone?.uniqueID

        let recordingConfig = SCRecordingOutputConfiguration()
        recordingConfig.outputURL = url
        recordingConfig.outputFileType = .mp4
        recordingConfig.videoCodecType = max(config.width, config.height) > 4096 ? .hevc : .h264

        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addRecordingOutput(SCRecordingOutput(configuration: recordingConfig, delegate: self))
        let current = Session(stream: stream)
        session.withLock { $0 = current }
        do {
            try await stream.startCapture()
            Task { [started = current.started] in
                try? await Task.sleep(for: .seconds(5))
                started.complete(.failure(RecorderError.startTimedOut))
            }
            try await current.started.wait()
        } catch {
            try? await stream.stopCapture()
            session.withLock { $0 = nil }
            throw error
        }
        return Started(display: option, microphone: microphone?.localizedName)
    }

    @MainActor
    public func prepareForCapture(microphoneID: String? = nil, captureMicrophone: Bool = true) async throws -> AVCaptureDevice? {
        // Ask for the microphone first: the screen prompt sends the user off to System Settings,
        // and asking in this order gets both prompts out of the way on the first attempt.
        let microphone: AVCaptureDevice?
        if captureMicrophone, let microphoneID {
            guard let selected = AVCaptureDevice(uniqueID: microphoneID) else { throw RecorderError.microphoneNotFound }
            microphone = selected
        } else {
            microphone = captureMicrophone ? AVCaptureDevice.default(for: .audio) : nil
        }
        if captureMicrophone {
            guard await AVCaptureDevice.requestAccess(for: .audio) else { throw RecorderError.microphoneDenied }
        }
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
            throw RecorderError.screenRecordingDenied
        }
        return microphone
    }

    /// Returns once the MP4 is fully written.
    public func stop() async throws {
        guard let current = session.withLock({ $0 }) else { throw RecorderError.notRecording }
        defer { session.withLock { $0 = nil } }
        Self.log.notice("Stopping ScreenCaptureKit stream")
        let stopResult = Completion()
        Task {
            do {
                try await current.stream.stopCapture()
                stopResult.complete(.success(()))
            } catch {
                stopResult.complete(.failure(error))
            }
        }
        Task {
            try? await Task.sleep(for: .seconds(10))
            stopResult.complete(.failure(RecorderError.stopTimedOut))
        }
        do { try await stopResult.wait() } catch {
            Self.log.error("stopCapture failed or timed out: \(error.localizedDescription, privacy: .public)")
            throw error
        }
        Task {
            try? await Task.sleep(for: .seconds(10))
            current.finished.complete(.failure(RecorderError.stopTimedOut))
        }
        do { try await current.finished.wait() } catch {
            Self.log.error("Timed out waiting for recording finish callback: \(error.localizedDescription, privacy: .public)")
            throw error
        }
    }
}

extension ScreenRecorder: SCStreamDelegate {
    public func stream(_ stream: SCStream, didStopWithError error: Error) {
        Self.log.error("ScreenCaptureKit didStopWithError: \(error.localizedDescription, privacy: .public)")
        guard let current = session.withLock({ state in defer { state = nil }; return state }) else { return }
        current.started.complete(.failure(error))
        current.finished.complete(.failure(error))
        onUnexpectedStop(error)
    }
}

extension ScreenRecorder: SCRecordingOutputDelegate {
    public func recordingOutputDidStartRecording(_ recordingOutput: SCRecordingOutput) {
        Self.log.notice("ScreenCaptureKit recording output started")
        session.withLock { $0 }?.started.complete(.success(()))
    }

    public func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        Self.log.notice("ScreenCaptureKit recording output finished")
        session.withLock { $0 }?.finished.complete(.success(()))
    }

    public func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: Error) {
        Self.log.error("ScreenCaptureKit recording output failed: \(error.localizedDescription, privacy: .public)")
        guard let current = session.withLock({ $0 }) else { return }
        current.started.complete(.failure(error))
        current.finished.complete(.failure(error))
    }
}

/// A one-shot result that can be awaited before or after it arrives; later results are ignored.
final class Completion: Sendable {
    private struct State {
        var result: Result<Void, Error>?
        var waiter: CheckedContinuation<Void, Error>?
    }

    private let state = Mutex(State())

    func complete(_ result: Result<Void, Error>) {
        let waiter = state.withLock { state -> CheckedContinuation<Void, Error>? in
            guard state.result == nil else { return nil }
            state.result = result
            defer { state.waiter = nil }
            return state.waiter
        }
        waiter?.resume(with: result)
    }

    func wait() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let result = state.withLock { state -> Result<Void, Error>? in
                if state.result == nil { state.waiter = continuation }
                return state.result
            }
            if let result { continuation.resume(with: result) }
        }
    }
}
