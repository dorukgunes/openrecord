import AppKit
import SwiftUI

@MainActor
final class RecordingPreflightPanel: NSPanel {
    var didClose: (() -> Void)?

    override func close() {
        super.close()
        let callback = didClose
        didClose = nil
        callback?()
    }
}

struct RecordingPreflightView: View {
    let model: AppModel
    let mode: AppModel.CaptureMode

    private var defaultMicrophoneName: String {
        model.microphones.first(where: \.isDefault)?.name ?? "System Default"
    }

    private var selectedMicrophoneName: String {
        guard let id = model.selectedMicrophoneID else { return defaultMicrophoneName }
        return model.microphones.first(where: { $0.id == id })?.name ?? defaultMicrophoneName
    }

    private var isReceivingAudio: Bool { model.microphoneMonitor.level > 0.035 }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: isReceivingAudio ? "waveform" : "mic")
                    .font(.system(size: 24, weight: .medium))
                    .symbolEffect(.pulse, options: .repeating, isActive: isReceivingAudio)
                    .frame(width: 38, height: 38)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 3) {
                    Text("Microphone input")
                        .font(.headline)
                    Text(selectedMicrophoneName)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }

            Picker("Input", selection: Binding(
                get: { model.selectedMicrophoneID },
                set: { model.selectedMicrophoneID = $0 }
            )) {
                Text("System Default · \(defaultMicrophoneName)").tag(String?.none)
                ForEach(model.microphones) { microphone in
                    Text(microphone.name).tag(Optional(microphone.id))
                }
            }

            HStack(spacing: 8) {
                Circle()
                    .fill(model.microphoneMonitor.isRunning ? (isReceivingAudio ? Color.green : Color.secondary.opacity(0.55)) : Color.red)
                    .frame(width: 8, height: 8)
                Text(statusText)
                    .font(.callout)
                    .foregroundStyle(model.microphoneMonitor.error == nil ? Color.secondary : Color.red)
            }

            ProgressView(value: model.microphoneMonitor.level)
                .tint(model.microphoneMonitor.level > 0.88 ? .red : .green)
                .animation(.easeOut(duration: 0.12), value: model.microphoneMonitor.level)
                .accessibilityLabel("Microphone input level")

            HStack {
                Button("Cancel") { model.cancelPreflight() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button(mode == .portion ? "Choose Area…" : "Start Recording") {
                    model.confirmPreflight()
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 4)
        }
        .padding(24)
        .frame(width: 440)
        .task {
            model.refreshMicrophones()
            await model.microphoneMonitor.start(microphoneID: model.selectedMicrophoneID)
        }
        .onChange(of: model.selectedMicrophoneID) { _, microphoneID in
            Task { await model.microphoneMonitor.start(microphoneID: microphoneID) }
        }
        .onDisappear { model.microphoneMonitor.stop() }
    }

    private var statusText: String {
        if let error = model.microphoneMonitor.error { return error }
        if isReceivingAudio { return "Microphone is receiving audio" }
        if model.microphoneMonitor.isRunning { return "Listening · speak to check your input" }
        return "Microphone level unavailable"
    }
}
