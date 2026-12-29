import OpenRecordCore
import Sparkle
import SwiftUI

@main
struct OpenRecordApp: App {
    @State private var model = AppModel()
    @State private var updater = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)

    var body: some Scene {
        MenuBarExtra {
            MenuContent(model: model, checkForUpdates: { updater.checkForUpdates(nil) })
        } label: {
            if model.isRecording {
                Label(model.elapsed, systemImage: "record.circle.fill")
                    .labelStyle(.titleAndIcon)
            } else {
                Image(systemName: "record.circle")
            }
        }
        .menuBarExtraStyle(.menu)
    }
}

struct MenuContent: View {
    let model: AppModel
    let checkForUpdates: () -> Void
    @State private var discardTarget: Recording?

    var body: some View {
        Group {
            recordButton
            Button("Record a Portion…") { model.recordPortion() }
                .keyboardShortcut("r", modifiers: [.control, .option, .shift])
                .disabled(model.state != .idle)
            if !model.displays.isEmpty {
                Picker("Display", selection: Binding(get: { model.selectedDisplayID }, set: { model.selectedDisplayID = $0 })) {
                    ForEach(model.displays) { display in
                        Text(verbatim: "\(display.name) (\(display.pixelWidth)×\(display.pixelHeight))")
                            .tag(Optional(display.id))
                    }
                }
                .disabled(model.state != .idle)
            }
            Menu("Microphone") {
                Picker("Input", selection: Binding(
                    get: { model.selectedMicrophoneID },
                    set: { model.selectedMicrophoneID = $0 }
                )) {
                    Text("System Default").tag(String?.none)
                    ForEach(model.microphones) { microphone in
                        Text(microphone.name).tag(Optional(microphone.id))
                    }
                }
            }
            .disabled(model.state != .idle)
            if let error = model.lastError {
                Button("⚠︎ \(error)") { model.clearError() }
                if model.privacySettingsURL != nil {
                    Button("Open Privacy Settings…") { model.openPrivacySettings() }
                }
            }

            Divider()

            Menu("Recent Recordings") {
                Button("Open Recordings Folder") { model.openLibraryFolder() }
                if !model.recent.isEmpty { Divider() }
                if model.recent.isEmpty {
                    Text("No recordings yet")
                }
                ForEach(model.recent) { recording in
                    Menu("\(recording.title) — \(subtitle(for: recording))") {
                        Button("Play") { model.open(recording) }
                        Button("Show in Finder") { model.reveal(recording) }
                        if recording.status != .recording {
                            Button("Discard Recording…", role: .destructive) { discardTarget = recording }
                        }
                        if recording.status == .ready, [.failed, .pending].contains(recording.transcriptStatus) {
                            Button("Transcribe Again") { model.retryTranscription(recording) }
                        }
                    }
                }
            }
            Menu("More…") {
                if model.transcribingCount > 0 {
                    Text("Transcribing \(model.transcribingCount) recording\(model.transcribingCount == 1 ? "" : "s")…")
                }
                if let setupError = model.transcriptionSetupError {
                    Text("Transcription is off: \(setupError)")
                    Button("Set Up Transcription…") { model.runTranscriptionSetup() }
                    Button("Check Again") { model.checkTranscriptionSetup() }
                }
                Menu("Connect via MCP") {
                    Button("Copy Claude Code Command") {
                        model.copyToClipboard("claude mcp add --scope user openrecord -- \"\(model.mcpServerPath)\"")
                    }
                    Button("Copy JSON Config") {
                        model.copyToClipboard("""
                            {"mcpServers": {"openrecord": {"command": "\(model.mcpServerPath)"}}}
                            """)
                    }
                }
                Divider()
                Toggle("Launch at Login", isOn: Binding(get: { model.launchesAtLogin }, set: { model.setLaunchesAtLogin($0) }))
                Button("Check for Updates…", action: checkForUpdates)
                Button("OpenRecord \(AppModel.version) on GitHub") { NSWorkspace.shared.open(AppModel.repositoryURL) }
                Button("Quit OpenRecord") { NSApplication.shared.terminate(nil) }
                    .keyboardShortcut("q")
            }
        }
        .confirmationDialog(
            "Discard this recording?",
            isPresented: Binding(get: { discardTarget != nil }, set: { if !$0 { discardTarget = nil } }),
            titleVisibility: .visible
        ) {
            Button("Discard Recording", role: .destructive) {
                if let discardTarget { model.discard(discardTarget) }
                discardTarget = nil
            }
            Button("Keep Recording", role: .cancel) { discardTarget = nil }
        } message: {
            Text("The video and transcript files will be permanently deleted.")
        }
    }

    @ViewBuilder
    private var recordButton: some View {
        switch model.state {
        case .idle:
            Button("Start Recording") { model.toggleRecording() }
                .keyboardShortcut("r", modifiers: [.control, .option])
        case .preflight:
            Text("Check microphone…")
        case .starting:
            Text("Starting…")
        case .selecting:
            Text("Select a portion…")
        case .recording:
            Button("Stop Recording (\(model.elapsed))") { model.toggleRecording() }
                .keyboardShortcut("r", modifiers: [.control, .option])
        case .stopping:
            Text("Saving…")
        }
    }

    private func subtitle(for recording: Recording) -> String {
        let duration = recording.duration.map(formatTimestamp) ?? "—"
        let status: String = switch (recording.status, recording.transcriptStatus) {
        case (.recording, _): "recording"
        case (.failed, _): "failed"
        case (_, .done): "transcribed"
        case (_, .pending) where recording.transcriptError != nil: "waiting for whisper"
        case (_, .pending), (_, .transcribing): "transcribing"
        case (_, .noAudio): "no audio"
        case (_, .failed): "transcription failed"
        }
        return "\(duration) · \(status)"
    }
}
