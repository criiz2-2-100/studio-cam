import AVFoundation
import CoreMedia
import Foundation

enum RecordingWriterError: LocalizedError {
    case invalidVideoSize
    case cannotConfigureWriter
    case startFailed(String)
    case appendFailed(String)
    case noVideo
    case writeFailed

    var errorDescription: String? {
        switch self {
        case .invalidVideoSize, .cannotConfigureWriter:
            return "The video recorder could not start with this camera format."
        case .startFailed(let message):
            return "The video could not start recording. \(message)"
        case .appendFailed(let message):
            return "The video stopped because the recorder could not save data. \(message)"
        case .noVideo:
            return "No camera frames were saved. Check your camera, then try again."
        case .writeFailed:
            return "The video could not be saved. Check that your disk has free space, then try again."
        }
    }
}

struct RecordingSummary: Sendable {
    let url: URL
    let duration: TimeInterval
    let videoFrames: Int
    let audioChunks: Int
    let droppedVideoFrames: Int
    let droppedAudioChunks: Int

    var hasAudio: Bool { audioChunks > 0 }
}

/// Writes camera frames and Logic Pro audio into one MP4 file in real time.
/// Both streams keep their host-clock timestamps, so audio stays matched to the camera picture.
final class RecordingWriter: @unchecked Sendable {
    private struct PreparedAudio {
        let samples: [Float]?
        let frameCount: Int
        let pts: CMTime
    }

    let outputURL: URL
    let startTime: CMTime
    let width: Int
    let height: Int
    let writerSampleRate: Double

    /// First camera frame timestamp, or nil until a frame has arrived.
    var anchoredStartTime: CMTime? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return sessionAnchor ?? firstVideoPTS
    }

    /// Earliest moment that is actually in the take: the first camera frame, when there is one.
    var takeStartTime: CMTime {
        stateLock.lock()
        defer { stateLock.unlock() }
        return sessionAnchor ?? firstVideoPTS ?? startTime
    }

    private let assetWriter: AVAssetWriter
    private let videoInput: AVAssetWriterInput
    private let audioInput: AVAssetWriterInput?
    private let lpcmFormat: CMAudioFormatDescription
    private let completion: (Result<RecordingSummary, Error>) -> Void

    private let stateLock = NSLock()
    private let controlQueue = DispatchQueue(label: "com.studiocam.writer.control", qos: .userInitiated)
    private let videoPumpQueue = DispatchQueue(label: "com.studiocam.writer.video", qos: .userInitiated)
    private let audioPumpQueue = DispatchQueue(label: "com.studiocam.writer.audio", qos: .userInitiated)

    private var videoTimer: DispatchSourceTimer?
    private var audioTimer: DispatchSourceTimer?

    // State guarded by stateLock.
    private var pendingVideo: [CMSampleBuffer] = []
    private var pendingAudio: [AudioChunk] = []
    private var videoEnded = false
    private var audioEnded = false
    private var videoDone = false
    private var audioDone = false
    private var endTime: CMTime?
    private var failed = false
    private var failure: Error?
    private var completionCalled = false
    private var finishStarted = false
    private var timersStopped = false
    private var sessionStarted = false
    private var sessionAnchor: CMTime?
    private var appendedVideoFrames = 0
    private var appendedAudioChunks = 0
    private var droppedVideoFrames = 0
    private var droppedAudioChunks = 0
    private var firstVideoPTS: CMTime?
    private var lastVideoPTS: CMTime?
    private var lastVideoDuration = CMTime(value: 1, timescale: 30)

    // State used only on audioPumpQueue.
    private var preparedAudio: [PreparedAudio] = []
    private var lastAudioEndPTS: CMTime?
    private var resampler: AVAudioConverter?
    private var resamplerSourceRate: Double = 0

    private let maxPendingVideo = 8
    private let maxPendingAudio = 640

    init(
        outputURL: URL,
        width: Int,
        height: Int,
        audioSampleRate: Double,
        includeAudio: Bool = true,
        completion: @escaping (Result<RecordingSummary, Error>) -> Void
    ) throws {
        guard width > 0, height > 0, width % 2 == 0, height % 2 == 0 else {
            throw RecordingWriterError.invalidVideoSize
        }
        let rate = (audioSampleRate.isFinite && audioSampleRate >= 8_000) ? audioSampleRate : 48_000

        self.outputURL = outputURL
        self.width = width
        self.height = height
        self.writerSampleRate = rate
        self.completion = completion

        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: width * height >= 1920 * 1080 ? 12_000_000 : 8_000_000,
                AVVideoMaxKeyFrameIntervalKey: 60,
                AVVideoExpectedSourceFrameRateKey: 30,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoAllowFrameReorderingKey: false,
                AVVideoH264EntropyModeKey: AVVideoH264EntropyModeCABAC
            ],
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
            ]
        ]

        let audioSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: rate,
            AVNumberOfChannelsKey: 2,
            AVEncoderBitRateKey: 256_000
        ]

        var asbd = AudioStreamBasicDescription(
            mSampleRate: rate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagsNativeEndian,
            mBytesPerPacket: 8,
            mFramesPerPacket: 1,
            mBytesPerFrame: 8,
            mChannelsPerFrame: 2,
            mBitsPerChannel: 32,
            mReserved: 0
        )
        var format: CMAudioFormatDescription?
        let formatStatus = CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            asbd: &asbd,
            layoutSize: 0,
            layout: nil,
            magicCookieSize: 0,
            magicCookie: nil,
            extensions: nil,
            formatDescriptionOut: &format
        )
        guard formatStatus == noErr, let format else {
            throw RecordingWriterError.cannotConfigureWriter
        }
        self.lpcmFormat = format

        let writer: AVAssetWriter
        do {
            writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
        } catch {
            throw RecordingWriterError.startFailed(error.localizedDescription)
        }
        self.assetWriter = writer

        let vInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        vInput.expectsMediaDataInRealTime = true
        guard writer.canAdd(vInput) else {
            throw RecordingWriterError.cannotConfigureWriter
        }
        writer.add(vInput)
        self.videoInput = vInput

        if includeAudio {
            let aInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings, sourceFormatHint: format)
            aInput.expectsMediaDataInRealTime = true
            guard writer.canAdd(aInput) else {
                throw RecordingWriterError.cannotConfigureWriter
            }
            writer.add(aInput)
            self.audioInput = aInput
        } else {
            self.audioInput = nil
        }

        guard writer.startWriting() else {
            throw RecordingWriterError.startFailed(writer.error?.localizedDescription ?? "Unknown writer error.")
        }

        // Setup time is not part of the take. The writer session starts at the first camera frame,
        // so sound and picture begin together even if the camera is still warming up.
        self.startTime = HostClock.now()
        if !includeAudio {
            audioDone = true
            audioEnded = true
        }
        startTimers()
    }

    deinit {
        videoTimer?.cancel()
        audioTimer?.cancel()
    }

    // MARK: - Input

    func setEndTime(_ time: CMTime) {
        stateLock.lock()
        if endTime == nil || time < endTime! {
            endTime = time
        }
        stateLock.unlock()
    }

    func appendVideo(_ sampleBuffer: CMSampleBuffer, hostPTS: CMTime) {
        guard CMSampleBufferDataIsReady(sampleBuffer) else { return }

        stateLock.lock()
        if failed || videoEnded || hostPTS < startTime {
            stateLock.unlock()
            return
        }
        if let endTime, hostPTS > endTime {
            stateLock.unlock()
            return
        }
        if pendingVideo.count >= maxPendingVideo {
            droppedVideoFrames += 1
            stateLock.unlock()
            return
        }
        stateLock.unlock()

        let prepared = Self.retimedVideoSample(sampleBuffer, hostPTS: hostPTS)

        stateLock.lock()
        // Re-check after the copy; the stream could have ended in the meantime.
        if failed || videoEnded || hostPTS < startTime || (endTime != nil && hostPTS > endTime!) {
            stateLock.unlock()
            return
        }
        if pendingVideo.count >= maxPendingVideo {
            droppedVideoFrames += 1
            stateLock.unlock()
            return
        }
        pendingVideo.append(prepared)
        stateLock.unlock()
    }

        func appendAudio(_ chunk: AudioChunk) {
        guard audioInput != nil, chunk.frameCount > 0 else { return }


        stateLock.lock()
        defer { stateLock.unlock() }
        if failed || audioEnded { return }
        if pendingAudio.count >= maxPendingAudio {
            droppedAudioChunks += 1
            return
        }
        pendingAudio.append(chunk)
    }

    func finishVideo() {
        stateLock.lock()
        videoEnded = true
        stateLock.unlock()
    }

    func finishAudio() {
        stateLock.lock()
        audioEnded = true
        stateLock.unlock()
    }

    /// Stops the writer and deletes the partial file. No completion is called.
    func cancel() {
        stateLock.lock()
        if completionCalled {
            stateLock.unlock()
            return
        }
        completionCalled = true
        failed = true
        stateLock.unlock()

        stopTimers()
        if assetWriter.status == .writing {
            assetWriter.cancelWriting()
        }
        try? FileManager.default.removeItem(at: outputURL)
    }

    // MARK: - Pump timers

    private func startTimers() {
        let vTimer = DispatchSource.makeTimerSource(queue: videoPumpQueue)
        vTimer.schedule(deadline: .now() + .milliseconds(2), repeating: .milliseconds(2), leeway: .milliseconds(1))
        vTimer.setEventHandler { [weak self] in self?.drainVideo() }
        videoTimer = vTimer
        vTimer.resume()

        let aTimer = DispatchSource.makeTimerSource(queue: audioPumpQueue)
        aTimer.schedule(deadline: .now() + .milliseconds(2), repeating: .milliseconds(2), leeway: .milliseconds(1))
        aTimer.setEventHandler { [weak self] in self?.drainAudio() }
        audioTimer = aTimer
        aTimer.resume()
    }

    private func stopTimers() {
        stateLock.lock()
        let alreadyStopped = timersStopped
        timersStopped = true
        stateLock.unlock()
        if alreadyStopped { return }
        videoTimer?.cancel()
        audioTimer?.cancel()
    }

    // MARK: - Video pump

    private func drainVideo() {
        stateLock.lock()
        let stopped = failed || videoDone
        stateLock.unlock()
        if stopped { return }

        if assetWriter.status == .failed {
            handleFailure(assetWriter.error ?? RecordingWriterError.writeFailed)
            return
        }
        guard assetWriter.status == .writing else { return }

        stateLock.lock()
        let needsSession = !sessionStarted
        let hasPendingVideo = !pendingVideo.isEmpty
        stateLock.unlock()
        if needsSession, hasPendingVideo {
            stateLock.lock()
            if !sessionStarted, let first = pendingVideo.first {
                sessionAnchor = CMSampleBufferGetPresentationTimeStamp(first)
                sessionStarted = true
                let anchor = sessionAnchor ?? startTime
                stateLock.unlock()
                assetWriter.startSession(atSourceTime: anchor)
            } else {
                stateLock.unlock()
            }
        }

        while videoInput.isReadyForMoreMediaData {
            stateLock.lock()
            let sample = pendingVideo.isEmpty ? nil : pendingVideo.removeFirst()
            stateLock.unlock()
            guard let sample else { break }

            let pts = CMSampleBufferGetPresentationTimeStamp(sample)
            let duration = CMSampleBufferGetDuration(sample)
            guard videoInput.append(sample) else {
                handleFailure(assetWriter.error ?? RecordingWriterError.appendFailed("The video encoder rejected a camera frame."))
                return
            }

            stateLock.lock()
            appendedVideoFrames += 1
            if firstVideoPTS == nil { firstVideoPTS = pts }
            lastVideoPTS = pts
            if duration.isValid, duration > .zero {
                lastVideoDuration = duration
            }
            stateLock.unlock()
        }

        stateLock.lock()
        let canFinish = videoEnded && pendingVideo.isEmpty && !videoDone
        stateLock.unlock()
        guard canFinish else { return }

        videoInput.markAsFinished()
        stateLock.lock()
        videoDone = true
        stateLock.unlock()
        controlQueue.async { [weak self] in self?.maybeFinishWriting() }
    }

    // MARK: - Audio pump

    private func drainAudio() {
        stateLock.lock()
        let stopped = failed || audioDone
        stateLock.unlock()
        if stopped { return }
        guard let audioInput else { return }

        if assetWriter.status == .failed {
            handleFailure(assetWriter.error ?? RecordingWriterError.writeFailed)
            return
        }
        guard assetWriter.status == .writing else { return }

        stateLock.lock()
        let hasVideoAnchor = firstVideoPTS != nil
        let videoClosedEmpty = videoDone && !hasVideoAnchor
        stateLock.unlock()

        if videoClosedEmpty {
            audioInput.markAsFinished()
            stateLock.lock()
            audioDone = true
            stateLock.unlock()
            controlQueue.async { [weak self] in self?.maybeFinishWriting() }
            return
        }

        // Audio waits for the first camera frame so the sound and picture begin at the same instant.
        guard hasVideoAnchor else { return }

        if preparedAudio.isEmpty {
            preparePendingAudio()
        }

        while audioInput.isReadyForMoreMediaData, !preparedAudio.isEmpty {
            stateLock.lock()
            let isFailed = failed
            stateLock.unlock()
            if isFailed { return }

            let piece = preparedAudio.removeFirst()
            guard appendPreparedAudio(piece) else {
                handleFailure(assetWriter.error ?? RecordingWriterError.appendFailed("The audio encoder rejected a sound buffer."))
                return
            }
        }

        stateLock.lock()
        let ended = audioEnded
        let rawEmpty = pendingAudio.isEmpty
        stateLock.unlock()

        guard ended, rawEmpty, preparedAudio.isEmpty else { return }

        audioInput.markAsFinished()
        stateLock.lock()
        audioDone = true
        stateLock.unlock()
        controlQueue.async { [weak self] in self?.maybeFinishWriting() }
    }

    private func preparePendingAudio() {
        stateLock.lock()
        let chunks = pendingAudio
        pendingAudio.removeAll(keepingCapacity: true)
        let cutoff = endTime
        let anchor = firstVideoPTS
        stateLock.unlock()

        guard !chunks.isEmpty, let anchor else { return }
        for chunk in chunks {
            prepare(chunk: chunk, cutoff: cutoff, anchor: anchor)
        }
    }

    private func prepare(chunk: AudioChunk, cutoff: CMTime?, anchor: CMTime) {
        let sourceRate = chunk.sampleRate
        guard sourceRate > 0, chunk.frameCount > 0, chunk.samples.count >= chunk.frameCount * 2 else { return }

        let sourceScale = CMTimeScale(sourceRate.rounded())
        let chunkEnd = CMTimeAdd(chunk.hostTime, CMTime(value: CMTimeValue(chunk.frameCount), timescale: sourceScale))

        var lowerBound = max(startTime, anchor)
        if let lastEnd = lastAudioEndPTS, lastEnd > lowerBound {
            lowerBound = lastEnd
        }
        let upperBound: CMTime
        if let cutoff {
            upperBound = min(chunkEnd, cutoff)
        } else {
            upperBound = chunkEnd
        }

        let effectiveStart = max(chunk.hostTime, lowerBound)
        guard upperBound > effectiveStart else { return }

        var skipFrames = Int(((effectiveStart - chunk.hostTime).safeSeconds * sourceRate).rounded())
        skipFrames = max(0, min(chunk.frameCount, skipFrames))
        var keepFrames = Int(((upperBound - effectiveStart).safeSeconds * sourceRate).rounded())
        keepFrames = max(0, min(chunk.frameCount - skipFrames, keepFrames))
        guard keepFrames > 0 else { return }

        let sliceStart = skipFrames * 2
        let sliceCount = keepFrames * 2
        guard sliceStart + sliceCount <= chunk.samples.count else { return }
        let slice = Array(chunk.samples[sliceStart..<(sliceStart + sliceCount)])
        let pieceHostStart = CMTimeAdd(chunk.hostTime, CMTime(value: CMTimeValue(skipFrames), timescale: sourceScale))

        var outputSamples = slice
        var outputFrames = keepFrames
        if abs(sourceRate - writerSampleRate) > 0.5 {
            guard let converted = resample(slice, frames: keepFrames, sourceRate: sourceRate) else { return }
            outputSamples = converted.samples
            outputFrames = converted.frames
            guard outputFrames > 0 else { return }
        }

        let outScale = CMTimeScale(writerSampleRate.rounded())
        let outDuration = CMTime(value: CMTimeValue(outputFrames), timescale: outScale)
        var piecePTS = pieceHostStart

        if let lastEnd = lastAudioEndPTS {
            let gap = (pieceHostStart - lastEnd).safeSeconds
            if gap <= 0.015 {
                // Absorb clock rounding and tiny packet jitter so the audio stays continuous.
                piecePTS = lastEnd
            } else if gap <= 2.0 {
                appendSilence(from: lastEnd, to: pieceHostStart)
                piecePTS = pieceHostStart
            } else {
                // A long stop (for example Logic Pro was closed and reopened): leave a real gap.
                piecePTS = pieceHostStart
            }
        }

        let piece = PreparedAudio(samples: outputSamples, frameCount: outputFrames, pts: piecePTS)
        preparedAudio.append(piece)
        lastAudioEndPTS = CMTimeAdd(piecePTS, outDuration)
    }

    private func appendSilence(from start: CMTime, to end: CMTime) {
        let scale = CMTimeScale(writerSampleRate.rounded())
        var cursor = start
        let maxChunkSeconds = 0.05
        while cursor < end {
            let remaining = (end - cursor).safeSeconds
            guard remaining > 0 else { break }
            let frames = max(1, Int(min(remaining, maxChunkSeconds) * writerSampleRate))
            let piece = PreparedAudio(samples: nil, frameCount: frames, pts: cursor)
            preparedAudio.append(piece)
            let next = CMTimeAdd(cursor, CMTime(value: CMTimeValue(frames), timescale: scale))
            if next <= cursor { break }
            cursor = next
        }
        lastAudioEndPTS = cursor
    }

    private func resample(
        _ samples: [Float],
        frames: Int,
        sourceRate: Double
    ) -> (samples: [Float], frames: Int)? {
        if resampler == nil || abs(resamplerSourceRate - sourceRate) > 0.5 {
            guard let inputFormat = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: sourceRate,
                channels: 2,
                interleaved: false
            ), let outputFormat = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: writerSampleRate,
                channels: 2,
                interleaved: false
            ), let converter = AVAudioConverter(from: inputFormat, to: outputFormat) else {
                return nil
            }
            converter.primeMethod = .none
            resampler = converter
            resamplerSourceRate = sourceRate
        }
        guard let converter = resampler else { return nil }

        let inFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sourceRate, channels: 2, interleaved: false)!
        let outFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: writerSampleRate, channels: 2, interleaved: false)!
        guard let inputBuffer = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: AVAudioFrameCount(frames)) else { return nil }
        inputBuffer.frameLength = AVAudioFrameCount(frames)
        let inChannels = inputBuffer.floatChannelData!
        let left = inChannels[0]
        let right = inChannels[1]
        var i = 0
        while i < frames {
            left[i] = samples[i * 2]
            right[i] = samples[i * 2 + 1]
            i += 1
        }

        let outputCapacity = AVAudioFrameCount(ceil(Double(frames) * writerSampleRate / sourceRate)) + 64
        guard let outputBuffer = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: outputCapacity) else { return nil }

        var provided = false
        var conversionError: NSError?
        let status = converter.convert(to: outputBuffer, error: &conversionError) { _, outStatus in
            if provided {
                outStatus.pointee = .noDataNow
                return nil
            }
            provided = true
            outStatus.pointee = .haveData
            return inputBuffer
        }
        guard status != .error, conversionError == nil else { return nil }

        let outFrames = Int(outputBuffer.frameLength)
        guard outFrames > 0 else { return nil }
        let outChannels = outputBuffer.floatChannelData!
        var result = [Float](repeating: 0, count: outFrames * 2)
        let outLeft = outChannels[0]
        let outRight = outChannels[1]
        var j = 0
        while j < outFrames {
            result[j * 2] = outLeft[j]
            result[j * 2 + 1] = outRight[j]
            j += 1
        }
        return (result, outFrames)
    }

    private func appendPreparedAudio(_ piece: PreparedAudio) -> Bool {
        guard let audioInput else { return false }
        let byteCount = piece.frameCount * 2 * MemoryLayout<Float>.size
        var block: CMBlockBuffer?
        let createStatus = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: byteCount,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: byteCount,
            flags: 0,
            blockBufferOut: &block
        )
        guard createStatus == kCMBlockBufferNoErr, let block else { return false }
        guard CMBlockBufferAssureBlockMemory(block) == kCMBlockBufferNoErr else { return false }

        let copyStatus: OSStatus
        if let samples = piece.samples, !samples.isEmpty {
            copyStatus = samples.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return OSStatus(paramErr) }
                return CMBlockBufferReplaceDataBytes(
                    with: base,
                    blockBuffer: block,
                    offsetIntoDestination: 0,
                    dataLength: byteCount
                )
            }
        } else {
            copyStatus = CMBlockBufferFillDataBytes(
                with: 0,
                blockBuffer: block,
                offsetIntoDestination: 0,
                dataLength: byteCount
            )
        }
        guard copyStatus == kCMBlockBufferNoErr else { return false }

        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: CMTimeScale(writerSampleRate.rounded())),
            presentationTimeStamp: piece.pts,
            decodeTimeStamp: .invalid
        )
        var sampleBuffer: CMSampleBuffer?
        let bufferStatus = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: block,
            formatDescription: lpcmFormat,
            sampleCount: piece.frameCount,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 0,
            sampleSizeArray: nil,
            sampleBufferOut: &sampleBuffer
        )
        guard bufferStatus == noErr, let sampleBuffer else { return false }
        guard audioInput.append(sampleBuffer) else { return false }

        stateLock.lock()
        appendedAudioChunks += 1
        stateLock.unlock()
        return true
    }

    // MARK: - Completion

    private func maybeFinishWriting() {
        stateLock.lock()
        let ready = videoDone && audioDone && !failed && !completionCalled && !finishStarted
        if ready { finishStarted = true }
        let hasSession = sessionStarted
        stateLock.unlock()
        guard ready else { return }

        guard hasSession else {
            stopTimers()
            if assetWriter.status == .writing {
                assetWriter.cancelWriting()
            }
            try? FileManager.default.removeItem(at: outputURL)
            finishUp(.failure(RecordingWriterError.noVideo))
            return
        }

        guard assetWriter.status == .writing else {
            if assetWriter.status == .failed {
                handleFailure(assetWriter.error ?? RecordingWriterError.writeFailed)
            }
            return
        }
        assetWriter.finishWriting { [weak self] in
            self?.writerDidFinish()
        }
    }

    private func writerDidFinish() {
        stateLock.lock()
        let status = assetWriter.status
        let error = assetWriter.error ?? failure
        let videoFrames = appendedVideoFrames
        let audioChunks = appendedAudioChunks
        let droppedVideo = droppedVideoFrames
        let droppedAudio = droppedAudioChunks
        let lastPTS = lastVideoPTS
        let lastDuration = lastVideoDuration
        let recordedEnd = lastPTS.map { $0 + lastDuration }
        let requestedEnd = endTime
        let firstVideo = firstVideoPTS
        let wasFailed = failed
        stateLock.unlock()

        if status == .completed, videoFrames > 0, !wasFailed {
            let takeStart = firstVideo ?? startTime
            let finalEnd = requestedEnd ?? recordedEnd ?? takeStart
            let duration = max(0, (finalEnd - takeStart).safeSeconds)
            let summary = RecordingSummary(
                url: outputURL,
                duration: duration,
                videoFrames: videoFrames,
                audioChunks: audioChunks,
                droppedVideoFrames: droppedVideo,
                droppedAudioChunks: droppedAudio
            )
            NSLog(
                "[StudioCam] Saved %@ (%.2fs, %d video frames, %d audio chunks, dropped video %d, dropped audio %d)",
                outputURL.lastPathComponent,
                duration,
                videoFrames,
                audioChunks,
                droppedVideo,
                droppedAudio
            )
            finishUp(.success(summary))
        } else {
            let finalError = error ?? (videoFrames == 0 ? RecordingWriterError.noVideo : RecordingWriterError.writeFailed)
            try? FileManager.default.removeItem(at: outputURL)
            finishUp(.failure(finalError))
        }
    }

    private func handleFailure(_ error: Error) {
        stateLock.lock()
        if failed || completionCalled {
            stateLock.unlock()
            return
        }
        failed = true
        failure = error
        stateLock.unlock()

        stopTimers()
        if assetWriter.status == .writing {
            assetWriter.cancelWriting()
        }
        let url = outputURL
        DispatchQueue.global(qos: .utility).async { [weak self] in
            try? FileManager.default.removeItem(at: url)
            guard let self else { return }
            self.finishUp(.failure(error))
        }
    }

    private func finishUp(_ result: Result<RecordingSummary, Error>) {
        stateLock.lock()
        if completionCalled {
            stateLock.unlock()
            return
        }
        completionCalled = true
        stateLock.unlock()
        stopTimers()
        DispatchQueue.main.async { [weak self] in
            self?.completion(result)
        }
    }

    // MARK: - Helpers

    private static func retimedVideoSample(_ sampleBuffer: CMSampleBuffer, hostPTS: CMTime) -> CMSampleBuffer {
        let existingPTS = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        if existingPTS.isValid, CMTimeCompare(existingPTS, hostPTS) == 0 {
            return sampleBuffer
        }

        var timing = CMSampleTimingInfo(
            duration: .invalid,
            presentationTimeStamp: hostPTS,
            decodeTimeStamp: .invalid
        )
        var entriesNeeded: CMItemCount = 1
        let timingStatus = CMSampleBufferGetSampleTimingInfoArray(
            sampleBuffer,
            entryCount: 1,
            arrayToFill: &timing,
            entriesNeededOut: &entriesNeeded
        )
        if timingStatus != noErr || entriesNeeded != 1 {
            timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: hostPTS, decodeTimeStamp: .invalid)
        }
        timing.presentationTimeStamp = hostPTS
        if !timing.duration.isValid || timing.duration <= .zero {
            timing.duration = CMTime(value: 1, timescale: 30)
        }
        timing.decodeTimeStamp = .invalid

        var copy: CMSampleBuffer?
        let copyStatus = CMSampleBufferCreateCopyWithNewTiming(
            allocator: kCFAllocatorDefault,
            sampleBuffer: sampleBuffer,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleBufferOut: &copy
        )
        return copyStatus == noErr && copy != nil ? copy! : sampleBuffer
    }
}
