import AppKit
import SwiftUI

enum AppModelRef {
    static weak var model: StudioModel?
}

final class StudioCamAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        if SnapshotRunner.isRequested {
            SnapshotRunner.runIfRequested()
            return
        }
        #endif
        Task { @MainActor in
            AppModelRef.model?.runAutoTestFromEnvironment()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model = AppModelRef.model, model.recordingPhase != .idle else {
            return .terminateNow
        }
        model.prepareForTermination {
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

@main
struct StudioCamApp: App {
    @NSApplicationDelegateAdaptor(StudioCamAppDelegate.self) private var appDelegate
    @StateObject private var model: StudioModel

    init() {
        let model = StudioModel()
        _model = StateObject(wrappedValue: model)
        AppModelRef.model = model
    }

    var body: some Scene {
        Window("Studio Cam", id: "studio-cam-main") {
            ContentView()
                .environmentObject(model)
                .frame(minWidth: 900, minHeight: 660)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .defaultSize(width: 1120, height: 800)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandMenu("Recording") {
                if model.recordingPhase == .recording {
                    Button("Stop and Save") {
                        model.stopRecording()
                    }
                    .keyboardShortcut("r", modifiers: .command)
                } else {
                    Button("Start Recording") {
                        model.toggleRecording()
                    }
                    .keyboardShortcut("r", modifiers: .command)
                    .disabled(!model.canStartRecording)
                }

                Divider()

                Button("Show Recordings in Finder") {
                    model.showRecordingsFolder()
                }
                .keyboardShortcut("o", modifiers: [.command, .shift])
            }
        }
    }
}
