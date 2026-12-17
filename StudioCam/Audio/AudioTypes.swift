import CoreMedia
import Foundation

enum AudioEngineStatus: Equatable {
    case waitingForLogic
    case connecting
    case connected(sampleRate: Double)
    case failed(String)

    var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }

    var sampleRate: Double? {
        if case .connected(let rate) = self { return rate }
        return nil
    }
}

/// A block of stereo Float32 audio from Logic Pro, still at the tap's native sample rate.
struct AudioChunk: Sendable {
    let samples: [Float]
    let frameCount: Int
    let hostTime: CMTime
    let hostTicks: UInt64
    let sampleTime: Double
    let sampleRate: Double
}
