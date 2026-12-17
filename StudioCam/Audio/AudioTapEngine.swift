import Accelerate
import AVFoundation
import CoreAudio
import CoreMedia
import Darwin
import Foundation

/// Captures only Logic Pro's audio with a private Core Audio process tap.
/// No virtual audio device and no changes to Logic Pro's output routing are needed.
final class AudioTapEngine: @unchecked Sendable {
    static let logicBundleID = "com.apple.logic10"

    private struct SystemOutputSignature: Equatable {
        let deviceID: AudioObjectID
        let nominalSampleRate: UInt64
    }

    private let controlQueue = DispatchQueue(label: "com.studiocam.audio.control", qos: .userInitiated)
    private let drainQueue = DispatchQueue(label: "com.studiocam.audio.drain", qos: .userInteractive)
    private let ringLock = NSLock()
    private let targetBundleID: String

    // Handlers. Set once before start().
    private var onStatus: ((AudioEngineStatus) -> Void)?
    private var onChunk: ((AudioChunk) -> Void)?
    private var onLevel: ((Float) -> Void)?

    // Values shared between the drain timer and the control queue.
    private var currentRing: AudioRingBuffer?
    private var drainTimer: DispatchSourceTimer?

    // Control-queue state.
    private var isStarted = false
    private var monitorTimer: DispatchSourceTimer?
    private var tapID: AudioObjectID = kAudioObjectUnknown
    private var aggregateID: AudioObjectID = kAudioObjectUnknown
    private var ioProcID: AudioDeviceIOProcID?
    private var activeProcessIDs: [AudioObjectID] = []
    private var activeSystemSignature: SystemOutputSignature?
    private var tapSampleRate: Double = 0
    private var lastStatus: AudioEngineStatus = .connecting
    private var nextRetryAt = Date.distantPast

    // Drain-queue state.
    private var displayPeak: Float = 0
    private var lastLevelEmit: CFTimeInterval = 0

    init() {
        let override = ProcessInfo.processInfo.environment["STUDIOCAM_AUDIO_BUNDLE_ID"]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let override, !override.isEmpty {
            targetBundleID = override
        } else {
            targetBundleID = Self.logicBundleID
        }
    }

    deinit {
        if let timer = drainTimer { timer.cancel() }
        if let timer = monitorTimer { timer.cancel() }
    }

    func start(
        onStatus: @escaping (AudioEngineStatus) -> Void,
        onChunk: @escaping (AudioChunk) -> Void,
        onLevel: @escaping (Float) -> Void
    ) {
        self.onStatus = onStatus
        self.onChunk = onChunk
        self.onLevel = onLevel
        startDrainTimer()
        controlQueue.async { [weak self] in
            self?.activate()
        }
    }

    /// Retries a failed connection right away. Keeps a healthy connection untouched.
    func retryNow() {
        controlQueue.async { [weak self] in
            guard let self, self.isStarted else { return }
            self.nextRetryAt = .distantPast
            self.refresh(force: true)
        }
    }

    func stop() {
        controlQueue.async { [weak self] in
            guard let self else { return }
            self.isStarted = false
            self.monitorTimer?.cancel()
            self.monitorTimer = nil
            self.teardownTap()
            self.drainTimer?.cancel()
            self.drainTimer = nil
            self.setCurrentRing(nil)
        }
    }

    // MARK: - Drain timer

    private func startDrainTimer() {
        let timer = DispatchSource.makeTimerSource(queue: drainQueue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(5), leeway: .milliseconds(2))
        timer.setEventHandler { [weak self] in
            self?.drain()
        }
        drainTimer = timer
        timer.resume()
    }

    private func drain() {
        guard let ring = currentRingCopy() else {
            decayLevel()
            return
        }

        var packets: [DrainedAudioPacket] = []
        _ = ring.drain(maxPackets: 192, into: &packets)

        var tickPeak: Float = 0
        if !packets.isEmpty {
            for packet in packets {
                let chunk = AudioChunk(
                    samples: packet.samples,
                    frameCount: packet.frameCount,
                    hostTime: HostClock.fromHostTicks(packet.hostTime),
                    hostTicks: packet.hostTime,
                    sampleTime: packet.sampleTime,
                    sampleRate: packet.sampleRate
                )
                onChunk?(chunk)

                var peak: Float = 0
                packet.samples.withUnsafeBufferPointer { buffer in
                    if let base = buffer.baseAddress, buffer.count > 0 {
                        vDSP_maxmgv(base, 1, &peak, vDSP_Length(buffer.count))
                    }
                }
                if peak > tickPeak { tickPeak = peak }
            }
        }

        displayPeak = max(tickPeak, displayPeak * 0.84)
        let now = CACurrentMediaTime()
        if now - lastLevelEmit >= 0.045 {
            lastLevelEmit = now
            onLevel?(min(1, displayPeak))
        }
    }

    private func decayLevel() {
        displayPeak *= 0.80
        if displayPeak < 0.0005 { displayPeak = 0 }
        let now = CACurrentMediaTime()
        if now - lastLevelEmit >= 0.045 {
            lastLevelEmit = now
            onLevel?(displayPeak)
        }
    }

    private func currentRingCopy() -> AudioRingBuffer? {
        ringLock.lock()
        defer { ringLock.unlock() }
        return currentRing
    }

    private func setCurrentRing(_ ring: AudioRingBuffer?) {
        ringLock.lock()
        currentRing = ring
        ringLock.unlock()
    }

    // MARK: - Control queue

    private func activate() {
        guard !isStarted else { return }
        isStarted = true
        lastStatus = .connecting
        publish(.connecting, force: true)

        let timer = DispatchSource.makeTimerSource(queue: controlQueue)
        timer.schedule(deadline: .now() + .milliseconds(900), repeating: .milliseconds(900), leeway: .milliseconds(150))
        timer.setEventHandler { [weak self] in
            self?.refresh(force: false)
        }
        monitorTimer = timer
        timer.resume()

        refresh(force: true)
    }

    private func publish(_ status: AudioEngineStatus, force: Bool = false) {
        if !force && status == lastStatus { return }
        lastStatus = status
        switch status {
        case .waitingForLogic:
            NSLog("[StudioCam] Audio: waiting for Logic Pro")
        case .connecting:
            NSLog("[StudioCam] Audio: connecting to Logic Pro")
        case .connected(let rate):
            NSLog("[StudioCam] Audio: connected to Logic Pro at %.0f Hz", rate)
        case .failed(let message):
            NSLog("[StudioCam] Audio: failed: %@", message)
        }
        DispatchQueue.main.async { [weak self] in
            self?.onStatus?(status)
        }
    }

    private func refresh(force: Bool) {
        guard isStarted else { return }

        let processIDs = targetProcessObjectIDs()
        let signature = Self.systemOutputSignature()
        let now = Date()

        if processIDs.isEmpty {
            if tapID != kAudioObjectUnknown {
                teardownTap()
            }
            activeProcessIDs = []
            activeSystemSignature = signature
            nextRetryAt = .distantPast
            publish(.waitingForLogic)
            return
        }

        if tapID != kAudioObjectUnknown,
           processIDs == activeProcessIDs,
           signature == activeSystemSignature {
            return
        }

        if !force && now < nextRetryAt {
            return
        }

        if tapID != kAudioObjectUnknown {
            teardownTap()
        }

        if case .failed = lastStatus {
            // Keep the visible error while retrying quietly.
        } else {
            publish(.connecting)
        }

        do {
            try setupTap(for: processIDs)
            activeProcessIDs = processIDs
            activeSystemSignature = signature
            nextRetryAt = .distantPast
            publish(.connected(sampleRate: tapSampleRate), force: true)
        } catch {
            teardownTap()
            activeProcessIDs = []
            activeSystemSignature = nil
            nextRetryAt = Date().addingTimeInterval(2.0)
            let localized = error as? LocalizedError
            let message = localized?.errorDescription ?? "Could not connect to Logic Pro. Check that Logic Pro is open, then try again."
            let detail = localized?.failureReason ?? error.localizedDescription
            NSLog("[StudioCam] Audio: setup failed: %@", detail)
            publish(.failed(message), force: true)
        }
    }

    private func setupTap(for processIDs: [AudioObjectID]) throws {
        let description = CATapDescription(stereoMixdownOfProcesses: processIDs)
        description.uuid = UUID()
        description.name = "Studio Cam - Logic Pro"
        description.isPrivate = true
        description.muteBehavior = .unmuted
        if #available(macOS 26.0, *) {
            description.isProcessRestoreEnabled = false
        }

        var newTapID = AudioObjectID(kAudioObjectUnknown)
        let createStatus = AudioHardwareCreateProcessTap(description, &newTapID)
        guard createStatus == noErr, newTapID != kAudioObjectUnknown else {
            throw AudioTapError.osStatus("create tap", createStatus)
        }
        tapID = newTapID

        let format = try Self.readTapFormat(tapID)
        tapSampleRate = format.sampleRate

        let tapUID = description.uuid.uuidString
        let aggregateUID = "com.studiocam.tap.\(UUID().uuidString)"
        let composition: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Studio Cam Tap",
            kAudioAggregateDeviceUIDKey: aggregateUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceSubDeviceListKey: [],
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapUIDKey: tapUID,
                    kAudioSubTapDriftCompensationKey: true
                ]
            ]
        ]

        var newAggregateID = AudioObjectID(kAudioObjectUnknown)
        let aggregateStatus = AudioHardwareCreateAggregateDevice(composition as CFDictionary, &newAggregateID)
        guard aggregateStatus == noErr, newAggregateID != kAudioObjectUnknown else {
            throw AudioTapError.osStatus("create aggregate", aggregateStatus)
        }
        aggregateID = newAggregateID

        let ring = AudioRingBuffer()
        let rate = format.sampleRate
        var newProcID: AudioDeviceIOProcID?
        let ioStatus = AudioDeviceCreateIOProcIDWithBlock(&newProcID, newAggregateID, nil) { @Sendable _, inputData, inputTime, _, _ in
            let timestamp = inputTime.pointee
            let flags = timestamp.mFlags
            let hostTicks: UInt64 = flags.contains(.hostTimeValid) ? timestamp.mHostTime : mach_absolute_time()
            let sampleTime: Double = flags.contains(.sampleTimeValid) ? timestamp.mSampleTime : 0

            let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inputData))
            let bufferCount = buffers.count
            guard bufferCount > 0 else { return }

            let firstChannels = Int(buffers[0].mNumberChannels)
            guard firstChannels > 0 else { return }
            let bytesPerFrame = firstChannels * MemoryLayout<Float>.size
            let frames = Int(buffers[0].mDataByteSize) / bytesPerFrame
            guard frames > 0 else { return }

            if bufferCount >= 2, firstChannels == 1,
               let left = buffers[0].mData?.assumingMemoryBound(to: Float.self),
               let right = buffers[1].mData?.assumingMemoryBound(to: Float.self) {
                ring.writePlanar(
                    left: left,
                    right: right,
                    frames: frames,
                    hostTime: hostTicks,
                    sampleTime: sampleTime,
                    sampleRate: rate
                )
            } else if let data = buffers[0].mData?.assumingMemoryBound(to: Float.self) {
                ring.writeInterleaved(
                    data,
                    frames: frames,
                    sourceChannels: firstChannels,
                    hostTime: hostTicks,
                    sampleTime: sampleTime,
                    sampleRate: rate
                )
            }
        }
        guard ioStatus == noErr, let procID = newProcID else {
            throw AudioTapError.osStatus("create audio callback", ioStatus)
        }
        ioProcID = procID

        setCurrentRing(ring)

        let startStatus = AudioDeviceStart(newAggregateID, procID)
        guard startStatus == noErr else {
            throw AudioTapError.osStatus("start audio capture", startStatus)
        }
    }

    private func teardownTap() {
        if aggregateID != kAudioObjectUnknown, let procID = ioProcID {
            AudioDeviceStop(aggregateID, procID)
            AudioDeviceDestroyIOProcID(aggregateID, procID)
        }
        ioProcID = nil

        if aggregateID != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = kAudioObjectUnknown
        }

        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = kAudioObjectUnknown
        }

        setCurrentRing(nil)
        tapSampleRate = 0
    }

    // MARK: - Core Audio queries

    private static func readTapFormat(_ tapID: AudioObjectID) throws -> TapFormat {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var asbd = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        let status = AudioObjectGetPropertyData(tapID, &address, 0, nil, &size, &asbd)
        guard status == noErr else {
            throw AudioTapError.osStatus("read audio format", status)
        }
        guard asbd.mFormatID == kAudioFormatLinearPCM,
              (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0,
              asbd.mBitsPerChannel == 32,
              asbd.mSampleRate >= 8_000,
              asbd.mChannelsPerFrame >= 1 else {
            throw AudioTapError.unsupportedFormat(
                "Logic Pro returned an audio format Studio Cam cannot read."
            )
        }
        return TapFormat(sampleRate: asbd.mSampleRate)
    }

    private func targetProcessObjectIDs() -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else {
            return []
        }
        let count = Int(size) / MemoryLayout<AudioObjectID>.size
        var objects = [AudioObjectID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &objects) == noErr else {
            return []
        }

        var result: [AudioObjectID] = []
        let wanted = targetBundleID
        for object in objects {
            let bundleID = Self.getString(object, kAudioProcessPropertyBundleID)
            if bundleID == wanted || bundleID.hasPrefix(wanted + ".") {
                result.append(object)
            }
        }
        return result.sorted()
    }

    private static func systemOutputSignature() -> SystemOutputSignature {
        let system = AudioObjectID(kAudioObjectSystemObject)

        var deviceAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID = AudioObjectID(kAudioObjectUnknown)
        var deviceSize = UInt32(MemoryLayout<AudioObjectID>.size)
        let deviceStatus = AudioObjectGetPropertyData(system, &deviceAddress, 0, nil, &deviceSize, &deviceID)
        guard deviceStatus == noErr, deviceID != kAudioObjectUnknown else {
            return SystemOutputSignature(deviceID: 0, nominalSampleRate: 0)
        }

        var rateAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var rate: Float64 = 0
        var rateSize = UInt32(MemoryLayout<Float64>.size)
        let rateStatus = AudioObjectGetPropertyData(deviceID, &rateAddress, 0, nil, &rateSize, &rate)
        let quantized = rateStatus == noErr ? UInt64((rate * 1000).rounded()) : 0

        return SystemOutputSignature(deviceID: deviceID, nominalSampleRate: quantized)
    }

    private static func getString(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: CFString = "" as CFString
        var size = UInt32(MemoryLayout<CFString>.size)
        let status = withUnsafeMutablePointer(to: &value) { pointer in
            AudioObjectGetPropertyData(object, &address, 0, nil, &size, UnsafeMutableRawPointer(pointer))
        }
        return status == noErr ? (value as String) : ""
    }
}

private struct TapFormat {
    let sampleRate: Double
}

enum AudioTapError: LocalizedError {
    case osStatus(String, OSStatus)
    case unsupportedFormat(String)

    var errorDescription: String? {
        switch self {
        case .osStatus:
            return "Could not access Logic Pro sound. Allow Studio Cam in System Settings, Privacy & Security, Screen & System Audio Recording, then click Try again."
        case .unsupportedFormat(let message):
            return message
        }
    }

    var failureReason: String? {
        switch self {
        case .osStatus(let step, let status):
            return "\(step) failed with status \(status)."
        case .unsupportedFormat(let message):
            return message
        }
    }
}
