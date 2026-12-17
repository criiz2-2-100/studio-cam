import AVFoundation
import CoreMedia
import CoreVideo
import Foundation

// Standalone recorder test (no camera or audio permission needed).
// Build and run with Scripts/run-self-test.sh.
// It feeds a synthetic 30 fps camera feed and a timed 1.0-1.2 s tone into the real
// RecordingWriter. ffmpeg/ffprobe are used afterwards to check codecs and A/V sync.

let width = 640
let height = 360

func host(_ offset: Double, from start: CMTime) -> CMTime {
    CMTimeAdd(start, CMTime(seconds: offset, preferredTimescale: 1_000_000_000))
}

func makePixelBuffer(bright: Bool) -> CVPixelBuffer {
    var buffer: CVPixelBuffer?
    let attrs: [String: Any] = [
        kCVPixelBufferCGImageCompatibilityKey as String: true,
        kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
    ]
    let status = CVPixelBufferCreate(
        kCFAllocatorDefault,
        width,
        height,
        kCVPixelFormatType_32BGRA,
        attrs as CFDictionary,
        &buffer
    )
    precondition(status == kCVReturnSuccess && buffer != nil)
    let pb = buffer!
    CVPixelBufferLockBaseAddress(pb, [])
    defer { CVPixelBufferUnlockBaseAddress(pb, []) }
    let base = CVPixelBufferGetBaseAddress(pb)!.assumingMemoryBound(to: UInt8.self)
    let bpr = CVPixelBufferGetBytesPerRow(pb)
    let b: UInt8 = bright ? 60 : 22
    let g: UInt8 = bright ? 235 : 22
    let r: UInt8 = bright ? 60 : 26
    for y in 0..<height {
        let row = base + y * bpr
        for x in 0..<width {
            row[x * 4 + 0] = b
            row[x * 4 + 1] = g
            row[x * 4 + 2] = r
            row[x * 4 + 3] = 255
        }
    }
    return pb
}

func makeVideoSample(bright: Bool, pts: CMTime) -> CMSampleBuffer {
    let pb = makePixelBuffer(bright: bright)
    var format: CMVideoFormatDescription?
    let fmtStatus = CMVideoFormatDescriptionCreateForImageBuffer(
        allocator: kCFAllocatorDefault,
        imageBuffer: pb,
        formatDescriptionOut: &format
    )
    precondition(fmtStatus == noErr && format != nil)
    var timing = CMSampleTimingInfo(
        duration: CMTime(value: 1, timescale: 30),
        presentationTimeStamp: pts,
        decodeTimeStamp: .invalid
    )
    var sample: CMSampleBuffer?
    let status = CMSampleBufferCreateReadyWithImageBuffer(
        allocator: kCFAllocatorDefault,
        imageBuffer: pb,
        formatDescription: format!,
        sampleTiming: &timing,
        sampleBufferOut: &sample
    )
    precondition(status == noErr && sample != nil)
    return sample!
}

let testDuration = 2.0
let eventStart = 1.0
let eventEnd = 1.2

let doneSemaphore = DispatchSemaphore(value: 0)
var keepAlive: [RecordingWriter] = []

func toneChunk(baseOffset: Double, sourceRate: Double, frames: Int, event: Bool) -> [Float] {
    var samples = [Float](repeating: 0, count: frames * 2)
    if event {
        let freq = 880.0
        for i in 0..<frames {
            let t = baseOffset + Double(i) / sourceRate
            let value = Float(sin(2.0 * Double.pi * freq * t) * 0.45)
            samples[i * 2] = value
            samples[i * 2 + 1] = value
        }
    }
    return samples
}

func runAVTest(name: String, writerRate: Double, sourceRate: Double, audioGap: ClosedRange<Double>? = nil) {
    let url = URL(fileURLWithPath: "/tmp/studio-cam-research/\(name).mp4")
    try? FileManager.default.removeItem(at: url)
    let writer: RecordingWriter
    do {
        writer = try RecordingWriter(
            outputURL: url,
            width: width,
            height: height,
            audioSampleRate: writerRate
        ) { result in
            keepAlive.removeAll()
            switch result {
            case .success(let summary):
                print("RESULT \(name): SUCCESS url=\(summary.url.path) duration=\(summary.duration) video=\(summary.videoFrames) audio=\(summary.audioChunks) droppedV=\(summary.droppedVideoFrames) droppedA=\(summary.droppedAudioChunks)")
            case .failure(let error):
                print("RESULT \(name): FAILURE \(error.localizedDescription)")
            }
            doneSemaphore.signal()
        }
    } catch {
        print("RESULT \(name): INIT FAILURE \(error.localizedDescription)")
        doneSemaphore.signal()
        return
    }
    keepAlive.append(writer)
    let start = writer.startTime

    let frameCount = Int(testDuration * 30.0)
    for i in 0..<frameCount {
        let offset = Double(i) / 30.0
        let event = offset >= eventStart && offset < eventEnd
        let sample = makeVideoSample(bright: event, pts: host(offset, from: start))
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + offset) {
            writer.appendVideo(sample, hostPTS: host(offset, from: start))
        }
    }

    let framesPerChunk = 512
    let sourceScale = CMTimeScale(sourceRate)
    let chunkCount = Int(ceil(testDuration * sourceRate / Double(framesPerChunk)))
    for j in 0..<chunkCount {
        let offset = Double(j * framesPerChunk) / sourceRate
        if let audioGap, audioGap.contains(offset) { continue }
        let chunkEnd = offset + Double(framesPerChunk) / sourceRate
        let event = chunkEnd > eventStart && offset < eventEnd
        let samples = toneChunk(baseOffset: offset, sourceRate: sourceRate, frames: framesPerChunk, event: event)
        let pts = CMTimeAdd(start, CMTime(value: CMTimeValue(j * framesPerChunk), timescale: sourceScale))
        let chunk = AudioChunk(
            samples: samples,
            frameCount: framesPerChunk,
            hostTime: pts,
            hostTicks: 0,
            sampleTime: offset * sourceRate,
            sampleRate: sourceRate
        )
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + offset) {
            writer.appendAudio(chunk)
        }
    }

    let stopTime = CMTimeAdd(start, CMTime(seconds: testDuration, preferredTimescale: 1_000_000_000))
    DispatchQueue.global().asyncAfter(deadline: .now() + testDuration + 0.05) {
        writer.setEndTime(stopTime)
    }
    DispatchQueue.global().asyncAfter(deadline: .now() + testDuration + 0.45) {
        writer.finishVideo()
        writer.finishAudio()
    }
}

func runVideoOnlyTest(name: String) {
    let url = URL(fileURLWithPath: "/tmp/studio-cam-research/\(name).mp4")
    try? FileManager.default.removeItem(at: url)
    let writer: RecordingWriter
    do {
        writer = try RecordingWriter(
            outputURL: url,
            width: width,
            height: height,
            audioSampleRate: 48000,
            includeAudio: false
        ) { result in
            keepAlive.removeAll()
            switch result {
            case .success(let summary):
                print("RESULT \(name): SUCCESS url=\(summary.url.path) duration=\(summary.duration) video=\(summary.videoFrames) audio=\(summary.audioChunks)")
            case .failure(let error):
                print("RESULT \(name): FAILURE \(error.localizedDescription)")
            }
            doneSemaphore.signal()
        }
    } catch {
        print("RESULT \(name): INIT FAILURE \(error.localizedDescription)")
        doneSemaphore.signal()
        return
    }
    keepAlive.append(writer)
    let start = writer.startTime

    for i in 0..<45 {
        let offset = Double(i) / 30.0
        let sample = makeVideoSample(bright: i % 15 == 0, pts: host(offset, from: start))
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + offset) {
            writer.appendVideo(sample, hostPTS: host(offset, from: start))
        }
    }
    let stopTime = CMTimeAdd(start, CMTime(seconds: 1.5, preferredTimescale: 1_000_000_000))
    DispatchQueue.global().asyncAfter(deadline: .now() + 1.55) {
        writer.setEndTime(stopTime)
    }
    DispatchQueue.global().asyncAfter(deadline: .now() + 1.95) {
        writer.finishVideo()
        writer.finishAudio()
    }
}

let mode = CommandLine.arguments.dropFirst().first ?? "av"
switch mode {
case "video":
    runVideoOnlyTest(name: "test-video-only")
case "resample":
    runAVTest(name: "test-resample", writerRate: 48000, sourceRate: 44100)
case "gap":
    runAVTest(name: "test-gap", writerRate: 48000, sourceRate: 44100, audioGap: 0.70...0.90)
default:
    runAVTest(name: "test-av", writerRate: 48000, sourceRate: 48000)
}

// The writer delivers its result on the main queue, so pump the main run loop.
let deadline = Date().addingTimeInterval(15)
while Date() < deadline {
    if RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05)), doneSemaphore.wait(timeout: .now()) == .success {
        break
    }
    if doneSemaphore.wait(timeout: .now()) == .success { break }
}
