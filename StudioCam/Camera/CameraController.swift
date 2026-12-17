import AVFoundation
import AppKit
import Combine
import CoreMedia
import Foundation

enum CameraState: Equatable {
    case idle
    case requestingPermission
    case denied
    case noCamera
    case starting
    case running
    case failed(String)
}

struct CameraDeviceInfo: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let isBuiltIn: Bool
}

enum CameraError: LocalizedError {
    case cannotAddInput
    case cannotAddOutput

    var errorDescription: String? {
        switch self {
        case .cannotAddInput:
            return "Studio Cam could not open the selected camera."
        case .cannotAddOutput:
            return "Studio Cam could not read video from the selected camera."
        }
    }
}

final class CameraController: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    @Published private(set) var state: CameraState = .idle
    @Published private(set) var devices: [CameraDeviceInfo] = []
    @Published private(set) var currentDeviceID: String?
    @Published private(set) var currentDeviceName: String?
    @Published private(set) var dimensions = CMVideoDimensions(width: 1920, height: 1080)
    @Published private(set) var isMirrored = true
    @Published private(set) var isMirroringSupported = true

    let session = AVCaptureSession()
    var onVideoSample: ((CMSampleBuffer, CMTime) -> Void)?

    private let sessionQueue = DispatchQueue(label: "com.studiocam.camera.session", qos: .userInitiated)
    private let videoOutputQueue = DispatchQueue(label: "com.studiocam.camera.frames", qos: .userInitiated)
    private let videoOutput = AVCaptureVideoDataOutput()
    private var activeDevice: AVCaptureDevice?
    private var observerTokens: [NSObjectProtocol] = []

    private let preferredCameraKey = "preferredCameraID"
    private let mirrorKeyPrefix = "mirror."

    override init() {
        super.init()
        videoOutput.alwaysDiscardsLateVideoFrames = true
        videoOutput.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ]
        videoOutput.setSampleBufferDelegate(self, queue: videoOutputQueue)
        installObservers()
    }

    deinit {
        for token in observerTokens {
            NotificationCenter.default.removeObserver(token)
        }
        sessionQueue.async { [session] in
            if session.isRunning { session.stopRunning() }
        }
    }

    // MARK: - Lifecycle

    func start() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            if state != .running, state != .starting, state != .requestingPermission {
                state = .starting
                configureAndStart()
            } else if state == .running {
                refreshDevicesOnly()
            }
        case .notDetermined:
            guard state != .requestingPermission else { return }
            state = .requestingPermission
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                DispatchQueue.main.async {
                    guard let self else { return }
                    if granted {
                        self.state = .idle
                        self.start()
                    } else {
                        self.state = .denied
                    }
                }
            }
        case .denied, .restricted:
            state = .denied
        @unknown default:
            state = .denied
        }
    }

    func handleAppBecameActive() {
        let authorized = AVCaptureDevice.authorizationStatus(for: .video) == .authorized
        if authorized {
            switch state {
            case .denied, .noCamera, .failed, .idle:
                start()
            case .running:
                refreshDevicesOnly()
            case .requestingPermission, .starting:
                break
            }
        } else if AVCaptureDevice.authorizationStatus(for: .video) == .denied || AVCaptureDevice.authorizationStatus(for: .video) == .restricted {
            if state == .running || state == .starting {
                state = .denied
                sessionQueue.async { [weak self] in
                    guard let self else { return }
                    if self.session.isRunning { self.session.stopRunning() }
                }
            } else if state == .requestingPermission || state == .idle {
                state = .denied
            }
        }
    }

    func checkAgain() {
        if AVCaptureDevice.authorizationStatus(for: .video) == .authorized {
            state = .idle
            start()
        } else {
            start()
        }
    }

    func selectDevice(id: String) {
        guard id != currentDeviceID else { return }
        UserDefaults.standard.set(id, forKey: preferredCameraKey)
        state = .starting
        configureAndStart()
    }

    func setMirrored(_ value: Bool) {
        guard let device = activeDevice else { return }
        UserDefaults.standard.set(value, forKey: mirrorKeyPrefix + device.uniqueID)
        isMirrored = value
        sessionQueue.async { [weak self] in
            self?.applyMirroringToOutput(device: device, mirrored: value)
        }
    }

    func openCameraSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Setup

    private static func discoverDevices() -> [AVCaptureDevice] {
        let types: [AVCaptureDevice.DeviceType] = [
            .builtInWideAngleCamera,
            .external,
            .continuityCamera
        ]
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: types,
            mediaType: .video,
            position: .unspecified
        )
        return discovery.devices.sorted { lhs, rhs in
            let lhsBuiltIn = lhs.deviceType == .builtInWideAngleCamera
            let rhsBuiltIn = rhs.deviceType == .builtInWideAngleCamera
            if lhsBuiltIn != rhsBuiltIn { return lhsBuiltIn }
            return lhs.localizedName.localizedCaseInsensitiveCompare(rhs.localizedName) == .orderedAscending
        }
    }

    private static func deviceInfo(from devices: [AVCaptureDevice]) -> [CameraDeviceInfo] {
        devices.map {
            CameraDeviceInfo(
                id: $0.uniqueID,
                name: $0.localizedName,
                isBuiltIn: $0.deviceType == .builtInWideAngleCamera
            )
        }
    }

    private func pickDevice(from devices: [AVCaptureDevice]) -> AVCaptureDevice? {
        if let preferred = UserDefaults.standard.string(forKey: preferredCameraKey),
           let match = devices.first(where: { $0.uniqueID == preferred }) {
            return match
        }
        if let builtIn = devices.first(where: { $0.deviceType == .builtInWideAngleCamera }) {
            return builtIn
        }
        return devices.first
    }

    private func mirrorPreference(for device: AVCaptureDevice) -> Bool {
        let key = mirrorKeyPrefix + device.uniqueID
        if UserDefaults.standard.object(forKey: key) != nil {
            return UserDefaults.standard.bool(forKey: key)
        }
        return device.deviceType == .builtInWideAngleCamera
    }

    private func refreshDevicesOnly() {
        let available = Self.discoverDevices()
        devices = Self.deviceInfo(from: available)
        if let currentID = currentDeviceID, !available.contains(where: { $0.uniqueID == currentID }) {
            handleDevicesChanged()
        }
    }

    private func configureAndStart() {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            let available = Self.discoverDevices()
            let infos = Self.deviceInfo(from: available)
            DispatchQueue.main.async {
                self.devices = infos
            }

            guard let device = self.pickDevice(from: available) else {
                DispatchQueue.main.async {
                    self.currentDeviceID = nil
                    self.currentDeviceName = nil
                    self.state = .noCamera
                }
                return
            }

            do {
                try self.configureSession(device: device)
            } catch {
                DispatchQueue.main.async {
                    self.state = .failed(error.localizedDescription)
                }
                return
            }

            if !self.session.isRunning {
                self.session.startRunning()
            }
            guard self.session.isRunning else {
                DispatchQueue.main.async {
                    self.state = .failed("The camera did not start. It may be in use by another app.")
                }
                return
            }

            self.applyMirroringToOutput(device: device, mirrored: self.mirrorPreference(for: device))

            let dims = CMVideoFormatDescriptionGetDimensions(device.activeFormat.formatDescription)
            let mirror = self.mirrorPreference(for: device)
            let mirrorSupported = self.videoOutput.connection(with: .video)?.isVideoMirroringSupported ?? true

            DispatchQueue.main.async {
                self.activeDevice = device
                self.currentDeviceID = device.uniqueID
                self.currentDeviceName = device.localizedName
                self.dimensions = dims.width > 0 && dims.height > 0 ? dims : CMVideoDimensions(width: 1920, height: 1080)
                self.isMirrored = mirror
                self.isMirroringSupported = mirrorSupported
                self.state = .running
            }
        }
    }

    private func configureSession(device: AVCaptureDevice) throws {
        session.beginConfiguration()
        do {
            for input in session.inputs {
                session.removeInput(input)
            }
            for output in session.outputs {
                session.removeOutput(output)
            }

            if session.canSetSessionPreset(.hd1920x1080) {
                session.sessionPreset = .hd1920x1080
            } else if session.canSetSessionPreset(.high) {
                session.sessionPreset = .high
            }

            let input = try AVCaptureDeviceInput(device: device)
            guard session.canAddInput(input) else {
                throw CameraError.cannotAddInput
            }
            session.addInput(input)

            videoOutput.alwaysDiscardsLateVideoFrames = true
            videoOutput.videoSettings = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
            ]
            guard session.canAddOutput(videoOutput) else {
                throw CameraError.cannotAddOutput
            }
            session.addOutput(videoOutput)
            session.commitConfiguration()

            applyMirroringToOutput(device: device, mirrored: mirrorPreference(for: device))
            configureFrameRate(device: device)
        } catch {
            session.commitConfiguration()
            throw error
        }
    }

    private func configureFrameRate(device: AVCaptureDevice) {
        let supportsThirty = device.activeFormat.videoSupportedFrameRateRanges.contains { range in
            range.minFrameRate <= 30.0 && range.maxFrameRate >= 30.0
        }
        guard supportsThirty else { return }
        do {
            try device.lockForConfiguration()
            let duration = CMTime(value: 1, timescale: 30)
            device.activeVideoMinFrameDuration = duration
            device.activeVideoMaxFrameDuration = duration
            device.unlockForConfiguration()
        } catch {
            // Keep the camera's default frame rate when it cannot be locked.
        }
    }

    private func applyMirroringToOutput(device: AVCaptureDevice, mirrored: Bool) {
        guard let connection = videoOutput.connection(with: .video) else { return }
        if connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            if connection.isVideoMirrored != mirrored {
                connection.isVideoMirrored = mirrored
            }
        }
    }

    // MARK: - Notifications

    private func installObservers() {
        let center = NotificationCenter.default
        let deviceNames: [Notification.Name] = [
            AVCaptureDevice.wasConnectedNotification,
            AVCaptureDevice.wasDisconnectedNotification
        ]
        for name in deviceNames {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.handleDevicesChanged()
            }
            observerTokens.append(token)
        }

        let sessionNames: [Notification.Name] = [
            AVCaptureSession.runtimeErrorNotification,
            AVCaptureSession.interruptionEndedNotification
        ]
        for name in sessionNames {
            let token = center.addObserver(forName: name, object: session, queue: .main) { [weak self] note in
                self?.handleSessionEvent(note)
            }
            observerTokens.append(token)
        }
    }

    private func handleDevicesChanged() {
        guard state == .running || state == .noCamera else {
            let infos = Self.deviceInfo(from: Self.discoverDevices())
            if !infos.isEmpty || state == .noCamera {
                devices = infos
            }
            return
        }
        let available = Self.discoverDevices()
        let infos = Self.deviceInfo(from: available)
        devices = infos

        if let currentID = currentDeviceID, available.contains(where: { $0.uniqueID == currentID }) {
            return
        }
        if available.isEmpty {
            sessionQueue.async { [weak self] in
                guard let self else { return }
                if self.session.isRunning { self.session.stopRunning() }
                DispatchQueue.main.async {
                    self.activeDevice = nil
                    self.currentDeviceID = nil
                    self.currentDeviceName = nil
                    self.state = .noCamera
                }
            }
        } else {
            state = .starting
            configureAndStart()
        }
    }

    private func handleSessionEvent(_ note: Notification) {
        guard state == .running else { return }
        if note.name == AVCaptureSession.runtimeErrorNotification {
            let error = note.userInfo?[AVCaptureSessionErrorKey] as? NSError
            sessionQueue.async { [weak self] in
                guard let self else { return }
                if !self.session.isRunning {
                    self.session.startRunning()
                }
                if !self.session.isRunning {
                    let message = error?.localizedDescription ?? "The camera stopped."
                    DispatchQueue.main.async {
                        self.state = .failed("The camera stopped: \(message)")
                    }
                }
            }
        } else if note.name == AVCaptureSession.interruptionEndedNotification {
            sessionQueue.async { [weak self] in
                guard let self else { return }
                if !self.session.isRunning {
                    self.session.startRunning()
                }
            }
        }
    }

    // MARK: - Video output

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let handler = onVideoSample else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let hostClock = HostClock.clock
        let hostPTS: CMTime
        if let syncClock = session.synchronizationClock {
            hostPTS = CMSyncConvertTime(pts, from: syncClock, to: hostClock)
        } else {
            hostPTS = pts
        }
        handler(sampleBuffer, hostPTS)
    }
}
