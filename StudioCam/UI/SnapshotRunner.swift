#if DEBUG
import AppKit
import SwiftUI

/// Developer-only offscreen renders, triggered with STUDIOCAM_SNAPSHOT_DIR in Debug builds.
@MainActor
enum SnapshotRunner {
    static var isRequested: Bool {
        ProcessInfo.processInfo.environment["STUDIOCAM_SNAPSHOT_DIR"] != nil
    }

    static func runIfRequested() {
        guard let directory = ProcessInfo.processInfo.environment["STUDIOCAM_SNAPSHOT_DIR"], !directory.isEmpty else {
            return
        }
        _ = NSApplication.shared
        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)

        let devices = [
            CameraDeviceInfo(id: "builtin", name: "MacBook Pro Camera", isBuiltIn: true),
            CameraDeviceInfo(id: "iphone", name: "Chris's iPhone Camera", isBuiltIn: false)
        ]

        let recordingModel = makeModel(
            cameraState: .running,
            cameraName: "MacBook Pro Camera",
            devices: devices,
            audioStatus: .connected(sampleRate: 44100),
            logicAppRunning: true,
            audioLevel: 0.34,
            recordingPhase: .recording,
            recordingElapsed: 14.2,
            lastSaved: nil,
            notice: nil
        )
        render(
            name: "01-recording",
            view: ContentView().environmentObject(recordingModel),
            size: CGSize(width: 1120, height: 800),
            directory: directory
        )

        let savedModel = makeModel(
            cameraState: .running,
            cameraName: "MacBook Pro Camera",
            devices: devices,
            audioStatus: .connected(sampleRate: 44100),
            logicAppRunning: true,
            audioLevel: 0.0,
            recordingPhase: .idle,
            recordingElapsed: 0,
            lastSaved: SavedTake(
                url: URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Movies/Studio Cam/Studio Cam 2026-12-17 at 10.42.17.mp4"),
                duration: 42.6,
                hasAudio: true
            ),
            notice: nil
        )
        render(
            name: "02-saved",
            view: ContentView().environmentObject(savedModel),
            size: CGSize(width: 1120, height: 800),
            directory: directory
        )

        let waitingModel = makeModel(
            cameraState: .running,
            cameraName: "MacBook Pro Camera",
            devices: devices,
            audioStatus: .waitingForLogic,
            logicAppRunning: false,
            audioLevel: 0.0,
            recordingPhase: .idle,
            recordingElapsed: 0,
            lastSaved: nil,
            notice: nil
        )
        render(
            name: "03-waiting-for-logic",
            view: ContentView().environmentObject(waitingModel),
            size: CGSize(width: 1120, height: 800),
            directory: directory
        )
        render(
            name: "04-audio-popover",
            view: AudioPopover()
                .environmentObject(savedModel)
                .preferredColorScheme(.dark),
            size: CGSize(width: 376, height: 520),
            directory: directory
        )
        render(
            name: "05-camera-popover",
            view: CameraPopover(isPresented: .constant(true))
                .environmentObject(savedModel)
                .preferredColorScheme(.dark),
            size: CGSize(width: 318, height: 330),
            directory: directory
        )

        let deniedModel = makeModel(
            cameraState: .denied,
            cameraName: nil,
            devices: devices,
            audioStatus: .waitingForLogic,
            logicAppRunning: false,
            audioLevel: 0.0,
            recordingPhase: .idle,
            recordingElapsed: 0,
            lastSaved: nil,
            notice: nil
        )
        render(
            name: "06-camera-denied",
            view: ContentView().environmentObject(deniedModel),
            size: CGSize(width: 1120, height: 800),
            directory: directory
        )
        render(
            name: "07-small-window",
            view: ContentView().environmentObject(savedModel),
            size: CGSize(width: 900, height: 660),
            directory: directory
        )

        let audioFailedModel = makeModel(
            cameraState: .running,
            cameraName: "MacBook Pro Camera",
            devices: devices,
            audioStatus: .failed("Studio Cam could not start Logic Pro sound. This can happen when the Mac is busy or low on memory. Click Try again. If it still fails, quit Studio Cam and open it again."),
            logicAppRunning: true,
            audioLevel: 0.0,
            recordingPhase: .idle,
            recordingElapsed: 0,
            lastSaved: nil,
            notice: nil
        )
        render(
            name: "08-audio-failed",
            view: AudioPopover()
                .environmentObject(audioFailedModel)
                .preferredColorScheme(.dark),
            size: CGSize(width: 376, height: 548),
            directory: directory
        )
        render(
            name: "09-idle-audio-failed",
            view: ContentView().environmentObject(audioFailedModel),
            size: CGSize(width: 1120, height: 800),
            directory: directory
        )

        exit(0)
    }

    private static func makeModel(
        cameraState: CameraState,
        cameraName: String?,
        devices: [CameraDeviceInfo],
        audioStatus: AudioEngineStatus,
        logicAppRunning: Bool,
        audioLevel: Float,
        recordingPhase: RecordingPhase,
        recordingElapsed: TimeInterval,
        lastSaved: SavedTake?,
        notice: Notice?
    ) -> StudioModel {
        let model = StudioModel()
        model.applySnapshotState(
            cameraState: cameraState,
            cameraName: cameraName,
            cameraDevices: devices,
            audioStatus: audioStatus,
            logicAppRunning: logicAppRunning,
            audioLevel: audioLevel,
            recordingPhase: recordingPhase,
            recordingElapsed: recordingElapsed,
            lastSaved: lastSaved,
            notice: notice
        )
        return model
    }

    private static func render<Content: View>(name: String, view: Content, size: CGSize, directory: String) {
        let renderer = ImageRenderer(content: view.frame(width: size.width, height: size.height))
        renderer.scale = 2
        let cgImage = renderer.cgImage
        guard let cgImage else {
            NSLog("[StudioCam] Snapshot failed: %@", name)
            return
        }
        let rep = NSBitmapImageRep(cgImage: cgImage)
        guard let data = rep.representation(using: .png, properties: [:]) else { return }
        let url = URL(fileURLWithPath: directory).appendingPathComponent("\(name).png")
        do {
            try data.write(to: url)
            NSLog("[StudioCam] Snapshot wrote %@", url.path)
        } catch {
            NSLog("[StudioCam] Snapshot write error: %@", error.localizedDescription)
        }
    }
}
#endif
