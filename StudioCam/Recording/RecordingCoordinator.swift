import AVFoundation
import CoreMedia
import Foundation

/// Owns the recording session between the capture callbacks and the file writer.
final class RecordingCoordinator: @unchecked Sendable {
    private let lock = NSLock()
    private let controlQueue = DispatchQueue(label: "com.studiocam.recording.coordinator", qos: .userInitiated)

    private var writer: RecordingWriter?
    private var startTime: CMTime?
    private var endTime: CMTime?
    private var finishWorkItem: DispatchWorkItem?
    private var generation: UInt64 = 0

    var onComplete: ((Result<RecordingSummary, Error>) -> Void)?

    static var recordingsDirectoryURL: URL {
        let movies = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).appendingPathComponent("Movies", isDirectory: true)
        return movies.appendingPathComponent("Studio Cam", isDirectory: true)
    }

    @discardableResult
    static func ensureRecordingsDirectory() throws -> URL {
        let directory = recordingsDirectoryURL
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private static func makeOutputURL() throws -> URL {
        let directory = try ensureRecordingsDirectory()
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let base = "Studio Cam \(formatter.string(from: Date()))"
        var url = directory.appendingPathComponent(base + ".mp4")
        var counter = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = directory.appendingPathComponent("\(base) \(counter).mp4")
            counter += 1
        }
        return url
    }

    /// First camera frame timestamp of the active take, or nil before the camera delivers a frame.
    var currentTakeStartTime: CMTime? {
        lock.lock()
        let activeWriter = writer
        lock.unlock()
        return activeWriter?.anchoredStartTime
    }

    /// Creates a new MP4 and starts accepting camera and audio samples.
    @discardableResult
    func start(width: Int, height: Int, audioSampleRate: Double, includeAudio: Bool = true) throws -> CMTime {
        let url = try Self.makeOutputURL()
        let newWriter: RecordingWriter
        do {
            newWriter = try RecordingWriter(
                outputURL: url,
                width: width,
                height: height,
                audioSampleRate: audioSampleRate,
                includeAudio: includeAudio
            ) { [weak self] result in
                self?.handleCompletion(result)
            }
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
        let start = newWriter.startTime

        lock.lock()
        generation &+= 1
        writer = newWriter
        startTime = start
        endTime = nil
        finishWorkItem?.cancel()
        finishWorkItem = nil
        lock.unlock()
        return start
    }

    func appendVideo(_ sampleBuffer: CMSampleBuffer, hostPTS: CMTime) {
        lock.lock()
        let activeWriter = writer
        lock.unlock()
        activeWriter?.appendVideo(sampleBuffer, hostPTS: hostPTS)
    }

    func appendAudio(_ chunk: AudioChunk) {
        lock.lock()
        let activeWriter = writer
        lock.unlock()
        activeWriter?.appendAudio(chunk)
    }

    /// Marks the stop moment. Samples up to this moment are kept; samples after it are dropped.
    @discardableResult
    func requestStop() -> TimeInterval {
        let now = HostClock.now()
        lock.lock()
        guard let activeWriter = writer, startTime != nil else {
            lock.unlock()
            return 0
        }
        if endTime == nil {
            endTime = now
            activeWriter.setEndTime(now)
        }
        let effectiveEnd = endTime ?? now
        let currentGeneration = generation
        let item = DispatchWorkItem { [weak self, weak activeWriter] in
            guard let self, let activeWriter else { return }
            self.lock.lock()
            let isCurrent = self.generation == currentGeneration
            self.lock.unlock()
            if isCurrent {
                activeWriter.finishVideo()
                activeWriter.finishAudio()
            }
        }
        finishWorkItem?.cancel()
        finishWorkItem = item
        let drainEnd = effectiveEnd + CMTime(seconds: 0.45, preferredTimescale: 1_000_000_000)
        let delay = max(0, (drainEnd - HostClock.now()).safeSeconds)
        let elapsed = max(0, (effectiveEnd - activeWriter.takeStartTime).safeSeconds)
        lock.unlock()

        controlQueue.asyncAfter(deadline: .now() + delay, execute: item)
        return elapsed
    }

    /// Stops immediately and deletes the unfinished file.
    func cancel() {
        lock.lock()
        generation &+= 1
        let activeWriter = writer
        writer = nil
        startTime = nil
        endTime = nil
        finishWorkItem?.cancel()
        finishWorkItem = nil
        lock.unlock()
        activeWriter?.cancel()
    }

    private func handleCompletion(_ result: Result<RecordingSummary, Error>) {
        lock.lock()
        writer = nil
        startTime = nil
        endTime = nil
        finishWorkItem?.cancel()
        finishWorkItem = nil
        let callback = onComplete
        lock.unlock()
        callback?(result)
    }
}
