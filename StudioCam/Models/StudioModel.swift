import AppKit
import AVFoundation
import Combine
import CoreMedia
import Foundation

enum RecordingPhase: Equatable {
    case idle
    case starting
    case recording
    case stopping

    var isBusy: Bool {
        self == .starting || self == .stopping
    }
}

struct SavedTake: Identifiable, Equatable {
    let id = UUID()
    let url: URL
    let duration: TimeInterval
    let hasAudio: Bool

    var fileName: String { url.lastPathComponent }
}

struct Notice: Identifiable, Equatable {
    let id = UUID()
    let message: String
}

@MainActor
final class StudioModel: ObservableObject {
    // Camera state shown in the UI.
    @Published private(set) var cameraState: CameraState = .idle
    @Published private(set) var cameraDevices: [CameraDeviceInfo] = []
    @Published private(set) var selectedCameraID: String?
    @Published private(set) var selectedCameraName: String?
    @Published private(set) var cameraMirrored = true
    @Published private(set) var canMirror = true
    @Published private(set) var cameraDimensions = CMVideoDimensions(width: 1920, height: 1080)

    // Logic Pro audio state.
    @Published private(set) var audioStatus: AudioEngineStatus = .connecting
    @Published private(set) var audioLevel: Float = 0
    @Published private(set) var logicAppRunning = false

    // Recording state.
    @Published private(set) var recordingPhase: RecordingPhase = .idle
    @Published private(set) var recordingElapsed: TimeInterval = 0
    @Published private(set) var lastSaved: SavedTake?
    @Published var notice: Notice?
    @Published var showAudioPopover = false

    let camera: CameraController
    let audioEngine: AudioTapEngine
    let coordinator: RecordingCoordinator

    private var cancellables = Set<AnyCancellable>()
    private var hasStarted = false
    private var elapsedTask: Task<Void, Never>?
    private var activityToken: NSObjectProtocol?
    private var terminationCompletion: (() -> Void)?

    // Optional scripted smoke test, used only when STUDIOCAM_AUTOTEST_OUT is set.
    private var autoTestOutputURL: URL?
    private var autoTestPeakLevel: Float = 0
    private var takePeakLevel: Float = 0
    private var autoTestTask: Task<Void, Never>?
    private var autoTestFinishing = false

    #if DEBUG
    private var suppressStartForSnapshots = false
    #endif

    init() {
        let camera = CameraController()
        let audioEngine = AudioTapEngine()
        let coordinator = RecordingCoordinator()
        self.camera = camera
        self.audioEngine = audioEngine
        self.coordinator = coordinator

        logicAppRunning = Self.isLogicRunning()

        coordinator.onComplete = { [weak self] result in
            Task { @MainActor [weak self] in
                self?.handleRecordingResult(result)
            }
        }

        camera.onVideoSample = { [coordinator] sampleBuffer, hostPTS in
            coordinator.appendVideo(sampleBuffer, hostPTS: hostPTS)
        }

        bindCamera()
        observeSystemEvents()
    }

    // MARK: - Startup

    func start() {
        #if DEBUG
        if suppressStartForSnapshots { return }
        #endif
        guard !hasStarted else { return }
        hasStarted = true

        let coordinator = self.coordinator
        audioEngine.start(
            onStatus: { [weak self] status in
                DispatchQueue.main.async {
                    self?.handleAudioStatus(status)
                }
            },
            onChunk: { [coordinator] chunk in
                coordinator.appendAudio(chunk)
            },
            onLevel: { [weak self] level in
                DispatchQueue.main.async {
                    guard let self, self.audioStatus.isConnected else { return }
                    self.audioLevel = level
                    if self.recordingPhase == .recording {
                        self.takePeakLevel = max(self.takePeakLevel, level)
                    }
                    if self.autoTestOutputURL != nil {
                        self.autoTestPeakLevel = max(self.autoTestPeakLevel, level)
                    }
                }
            }
        )

        camera.start()
        refreshLogicRunning()
    }

    func shutdown() {
        audioEngine.stop()
        camera.onVideoSample = nil
    }

    private func bindCamera() {
        camera.$state
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.cameraState = $0 }
            .store(in: &cancellables)

        camera.$devices
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.cameraDevices = $0 }
            .store(in: &cancellables)

        camera.$currentDeviceID
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.selectedCameraID = $0 }
            .store(in: &cancellables)

        camera.$currentDeviceName
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.selectedCameraName = $0 }
            .store(in: &cancellables)

        camera.$dimensions
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.cameraDimensions = $0 }
            .store(in: &cancellables)

        camera.$isMirrored
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.cameraMirrored = $0 }
            .store(in: &cancellables)

        camera.$isMirroringSupported
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.canMirror = $0 }
            .store(in: &cancellables)
    }

    private func observeSystemEvents() {
        let center = NotificationCenter.default
        center.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.camera.handleAppBecameActive()
                self.refreshLogicRunning()
            }
        }

        let workspaceCenter = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            workspaceCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.refreshLogicRunning()
                }
            }
        }
    }

    // MARK: - Logic Pro audio

    private static func isLogicRunning() -> Bool {
        NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == AudioTapEngine.logicBundleID }
    }

    private func refreshLogicRunning() {
        logicAppRunning = Self.isLogicRunning()
    }

    private func handleAudioStatus(_ status: AudioEngineStatus) {
        audioStatus = status
        if !status.isConnected {
            audioLevel = 0
        }
    }

    func retryAudio() {
        audioStatus = .connecting
        audioEngine.retryNow()
    }

    func openLogicPro() {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: AudioTapEngine.logicBundleID) else {
            notice = Notice(message: "Logic Pro was not found on this Mac.")
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { [weak self] _, error in
            DispatchQueue.main.async {
                if let error {
                    self?.notice = Notice(message: "Could not open Logic Pro: \(error.localizedDescription)")
                }
            }
        }
    }

    func openAudioPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Camera actions

    func selectCamera(id: String) {
        guard recordingPhase == .idle else { return }
        camera.selectDevice(id: id)
    }

    func setMirrored(_ value: Bool) {
        guard recordingPhase == .idle else { return }
        camera.setMirrored(value)
    }

    func checkCameraAgain() {
        camera.checkAgain()
    }

    func openCameraSettings() {
        camera.openCameraSettings()
    }

    // MARK: - Recording

    var canStartRecording: Bool {
        recordingPhase == .idle && cameraState == .running
    }

    var isRecording: Bool {
        recordingPhase == .recording || recordingPhase == .stopping
    }

    var willRecordAudio: Bool {
        audioStatus.isConnected
    }

    func toggleRecording() {
        switch recordingPhase {
        case .idle:
            startRecordingFromUser()
        case .recording:
            stopRecording()
        case .starting, .stopping:
            break
        }
    }

    private static let audioNotConnectedMessage = "Logic Pro sound is not connected, so the recording did not start. Check the Audio panel, then try again."

    private func startRecordingFromUser() {
        guard recordingPhase == .idle, cameraState == .running else { return }
        guard willRecordAudio else {
            showAudioNotConnectedNotice()
            return
        }
        startRecording()
    }

    private func showAudioNotConnectedNotice() {
        notice = Notice(message: Self.audioNotConnectedMessage)
        showAudioPopover = true
        audioEngine.retryNow()
    }

    /// Starts a take. A take without Logic Pro sound only starts when a caller asks for it.
    private func startRecording(allowVideoOnly: Bool = false) {
        guard recordingPhase == .idle, cameraState == .running else { return }
        guard willRecordAudio || allowVideoOnly else {
            showAudioNotConnectedNotice()
            return
        }
        notice = nil
        lastSaved = nil
        takePeakLevel = 0
        recordingPhase = .starting
        recordingElapsed = 0

        let width = Int(cameraDimensions.width)
        let height = Int(cameraDimensions.height)
        let audioRate = audioStatus.sampleRate ?? 48_000

        do {
            try coordinator.start(
                width: width,
                height: height,
                audioSampleRate: audioRate,
                includeAudio: willRecordAudio
            )
            recordingPhase = .recording
            startElapsedUpdates()
            beginActivity()
        } catch {
            recordingPhase = .idle
            notice = Notice(message: error.localizedDescription)
        }
    }

    func stopRecording() {
        guard recordingPhase == .recording else { return }
        recordingPhase = .stopping
        stopElapsedUpdates()
        recordingElapsed = coordinator.requestStop()
    }

    private func handleRecordingResult(_ result: Result<RecordingSummary, Error>) {
        endActivity()
        stopElapsedUpdates()
        recordingPhase = .idle

        switch result {
        case .success(let summary):
            lastSaved = SavedTake(url: summary.url, duration: summary.duration, hasAudio: summary.hasAudio)
            if summary.hasAudio, takePeakLevel < 0.0005 {
                notice = Notice(message: "No Logic Pro sound arrived during this take. If Logic Pro was playing, open the Audio panel and check System Audio Recording.")
            } else {
                notice = nil
            }
        case .failure(let error):
            recordingElapsed = 0
            notice = Notice(message: error.localizedDescription)
        }

        if autoTestOutputURL != nil {
            switch result {
            case .success(let summary):
                finishAutoTest(summary: summary, error: nil)
            case .failure(let error):
                finishAutoTest(summary: nil, error: error.localizedDescription)
            }
        }

        if let completion = terminationCompletion {
            terminationCompletion = nil
            completion()
        }
    }

    private func startElapsedUpdates() {
        stopElapsedUpdates()
        elapsedTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 50_000_000)
                guard !Task.isCancelled else { break }
                guard let self, self.recordingPhase == .recording else { continue }
                if let start = self.coordinator.currentTakeStartTime {
                    self.recordingElapsed = max(0, (HostClock.now() - start).safeSeconds)
                }
            }
        }
    }

    private func stopElapsedUpdates() {
        elapsedTask?.cancel()
        elapsedTask = nil
    }

    private func beginActivity() {
        endActivity()
        activityToken = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled, .suddenTerminationDisabled],
            reason: "Studio Cam is recording video with Logic Pro audio."
        )
    }

    private func endActivity() {
        if let token = activityToken {
            ProcessInfo.processInfo.endActivity(token)
            activityToken = nil
        }
    }

    // MARK: - Saved takes and notes

    func showSavedTake(_ take: SavedTake) {
        if FileManager.default.fileExists(atPath: take.url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([take.url])
        } else {
            showRecordingsFolder()
        }
    }

    func playSavedTake(_ take: SavedTake) {
        if FileManager.default.fileExists(atPath: take.url.path) {
            NSWorkspace.shared.open(take.url)
        }
    }

    func showRecordingsFolder() {
        do {
            let directory = try RecordingCoordinator.ensureRecordingsDirectory()
            NSWorkspace.shared.open(directory)
        } catch {
            notice = Notice(message: "Could not open the recordings folder: \(error.localizedDescription)")
        }
    }

    func dismissSavedTake() {
        lastSaved = nil
    }

    func dismissNotice() {
        notice = nil
    }

    // MARK: - App termination

    func prepareForTermination(completion: @escaping () -> Void) {
        guard recordingPhase != .idle else {
            completion()
            return
        }
        terminationCompletion = completion
        if recordingPhase == .recording {
            stopRecording()
        }
    }

    // MARK: - Scripted smoke test

    /// Runs only when STUDIOCAM_AUTOTEST_OUT is set. It waits for permissions and Logic Pro,
    /// records a short real take, writes a JSON report, then quits.
    func runAutoTestFromEnvironment() {
        let env = ProcessInfo.processInfo.environment
        guard let outputPath = env["STUDIOCAM_AUTOTEST_OUT"], !outputPath.isEmpty else { return }
        start()

        autoTestOutputURL = URL(fileURLWithPath: outputPath)
        autoTestPeakLevel = 0
        autoTestFinishing = false
        let recordSeconds = max(1.0, Double(env["STUDIOCAM_AUTOTEST_RECORD"] ?? "") ?? 4.0)
        let waitSeconds = max(5.0, Double(env["STUDIOCAM_AUTOTEST_WAIT"] ?? "") ?? 25.0)
        let allowVideoOnly = env["STUDIOCAM_AUTOTEST_ALLOW_SILENT"] == "1"

        autoTestTask?.cancel()
        autoTestTask = Task { [weak self] in
            guard let self else { return }
            let deadline = Date().addingTimeInterval(waitSeconds)
            while Date() < deadline, !Task.isCancelled {
                if self.cameraState == .running, (self.audioStatus.isConnected || allowVideoOnly) { break }
                try? await Task.sleep(nanoseconds: 250_000_000)
            }

            guard self.cameraState == .running else {
                self.finishAutoTest(
                    summary: nil,
                    error: "Camera not ready (state: \(Self.describe(self.cameraState)), audio: \(Self.describe(self.audioStatus)))."
                )
                return
            }

            if allowVideoOnly {
                self.startRecording(allowVideoOnly: true)
            } else {
                self.toggleRecording()
            }
            guard self.recordingPhase == .recording else {
                self.finishAutoTest(summary: nil, error: self.notice?.message ?? "Recording did not start.")
                return
            }

            try? await Task.sleep(nanoseconds: UInt64(recordSeconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self.stopRecording()
        }
    }

    private func finishAutoTest(summary: RecordingSummary?, error: String?) {
        guard !autoTestFinishing, let outputURL = autoTestOutputURL else { return }
        autoTestFinishing = true
        autoTestTask?.cancel()

        var report: [String: Any] = [
            "cameraState": Self.describe(cameraState),
            "audioStatus": Self.describe(audioStatus),
            "logicAppRunning": logicAppRunning,
            "recordingPhase": Self.describe(recordingPhase),
            "cameraName": selectedCameraName ?? "",
            "cameraWidth": Int(cameraDimensions.width),
            "cameraHeight": Int(cameraDimensions.height),
            "peakAudioLevel": Double(autoTestPeakLevel),
            "error": error ?? ""
        ]
        if let summary {
            report["filePath"] = summary.url.path
            report["duration"] = summary.duration
            report["videoFrames"] = summary.videoFrames
            report["audioChunks"] = summary.audioChunks
            report["droppedVideoFrames"] = summary.droppedVideoFrames
            report["droppedAudioChunks"] = summary.droppedAudioChunks
            report["hasAudio"] = summary.hasAudio
        }

        do {
            let data = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: outputURL)
        } catch {
            NSLog("[StudioCam] Autotest report write failed: %@", error.localizedDescription)
        }
        NSLog("[StudioCam] AUTOTEST DONE: %@", String(data: (try? JSONSerialization.data(withJSONObject: report, options: [.sortedKeys])) ?? Data(), encoding: .utf8) ?? "")

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            exit(0)
        }
    }

    private static func describe(_ state: CameraState) -> String {
        switch state {
        case .idle: return "idle"
        case .requestingPermission: return "requestingPermission"
        case .denied: return "denied"
        case .noCamera: return "noCamera"
        case .starting: return "starting"
        case .running: return "running"
        case .failed(let message): return "failed(\(message))"
        }
    }

    private static func describe(_ status: AudioEngineStatus) -> String {
        switch status {
        case .waitingForLogic: return "waitingForLogic"
        case .connecting: return "connecting"
        case .connected(let rate): return "connected(\(Int(rate.rounded()))Hz)"
        case .failed(let message): return "failed(\(message))"
        }
    }

    private static func describe(_ phase: RecordingPhase) -> String {
        switch phase {
        case .idle: return "idle"
        case .starting: return "starting"
        case .recording: return "recording"
        case .stopping: return "stopping"
        }
    }

    #if DEBUG
    /// Sets view state for offscreen UI renders. Never starts capture services.
    func applySnapshotState(
        cameraState: CameraState,
        cameraName: String?,
        cameraDevices: [CameraDeviceInfo],
        audioStatus: AudioEngineStatus,
        logicAppRunning: Bool,
        audioLevel: Float,
        recordingPhase: RecordingPhase,
        recordingElapsed: TimeInterval,
        lastSaved: SavedTake?,
        notice: Notice?
    ) {
        suppressStartForSnapshots = true
        self.cameraState = cameraState
        self.cameraDevices = cameraDevices
        self.selectedCameraID = cameraDevices.first?.id
        self.selectedCameraName = cameraName
        self.audioStatus = audioStatus
        self.logicAppRunning = logicAppRunning
        self.audioLevel = audioLevel
        self.recordingPhase = recordingPhase
        self.recordingElapsed = recordingElapsed
        self.lastSaved = lastSaved
        self.notice = notice
    }
    #endif
}
