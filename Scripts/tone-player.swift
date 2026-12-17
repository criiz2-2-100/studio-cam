import AVFoundation
import AppKit
import Foundation

// Tiny test sound source. Build it as TonePlayer.app with bundle ID com.studiocam.toneplayer
// and run Studio Cam with STUDIOCAM_AUDIO_BUNDLE_ID=com.studiocam.toneplayer to test the
// real system-audio capture path when Logic Pro is not playing.

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)

let engine = AVAudioEngine()
let player = AVAudioPlayerNode()
let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
engine.attach(player)
engine.connect(player, to: engine.mainMixerNode, format: format)

let sampleRate = 48_000.0
let frames = AVAudioFrameCount(sampleRate * 2.0)
let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
buffer.frameLength = frames
let left = buffer.floatChannelData![0]
let right = buffer.floatChannelData![1]
for i in 0..<Int(frames) {
    let t = Double(i) / sampleRate
    // Short fade at loop edges avoids clicks.
    let fade = min(1.0, min(t, 2.0 - t) / 0.01)
    let value = Float(sin(2.0 * Double.pi * 440.0 * t) * 0.28 * fade)
    left[i] = value
    right[i] = value
}

do {
    try engine.start()
    player.scheduleBuffer(buffer, at: nil, options: .loops)
    player.play()
} catch {
    fputs("TonePlayer failed: \(error.localizedDescription)\n", stderr)
    exit(1)
}

print("TonePlayer playing 440 Hz")
fflush(stdout)
app.run()
