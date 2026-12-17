import Foundation
import Synchronization

struct DrainedAudioPacket: Sendable {
    let samples: [Float]
    let frameCount: Int
    let hostTime: UInt64
    let sampleTime: Double
    let sampleRate: Double
}

/// A single-producer, single-consumer ring buffer.
/// The audio IO thread writes samples and timestamps without locks or allocations.
/// A timer on a separate queue drains the samples into the recorder.
final class AudioRingBuffer: @unchecked Sendable {
    private struct PacketMeta {
        var startFrame: UInt64 = 0
        var hostTime: UInt64 = 0
        var sampleTime: Double = 0
        var sampleRate: Double = 0
        var frameCount: UInt32 = 0
    }

    private let capacityFrames: Int
    private let capacityMask: Int
    private let packetCapacity: Int
    private let packetMask: Int
    private let storage: UnsafeMutablePointer<Float>
    private let packets: UnsafeMutablePointer<PacketMeta>

    private let head = Atomic<UInt64>(0)
    private let tail = Atomic<UInt64>(0)
    private let packetHead = Atomic<UInt64>(0)
    private let packetTail = Atomic<UInt64>(0)
    private let droppedFrames = Atomic<UInt64>(0)
    private let droppedPackets = Atomic<UInt64>(0)

    init(capacityFrames: Int = 1 << 21, packetCapacity: Int = 8192) {
        precondition(capacityFrames > 0 && capacityFrames & (capacityFrames - 1) == 0)
        precondition(packetCapacity > 0 && packetCapacity & (packetCapacity - 1) == 0)
        self.capacityFrames = capacityFrames
        self.capacityMask = capacityFrames - 1
        self.packetCapacity = packetCapacity
        self.packetMask = packetCapacity - 1
        self.storage = UnsafeMutablePointer<Float>.allocate(capacity: capacityFrames * 2)
        self.packets = UnsafeMutablePointer<PacketMeta>.allocate(capacity: packetCapacity)
        // Touch every page now, so the real-time writer never takes a first-touch page fault.
        self.storage.initialize(repeating: 0, count: capacityFrames * 2)
        self.packets.initialize(repeating: PacketMeta(), count: packetCapacity)
    }

    deinit {
        storage.deinitialize(count: capacityFrames * 2)
        storage.deallocate()
        packets.deinitialize(count: packetCapacity)
        packets.deallocate()
    }

    var droppedFrameCount: UInt64 {
        droppedFrames.load(ordering: .relaxed)
    }

    var droppedPacketCount: UInt64 {
        droppedPackets.load(ordering: .relaxed)
    }

    // MARK: - Real-time producer side

    @inline(__always)
    private func reserve(
        frames: Int,
        hostTime: UInt64,
        sampleTime: Double,
        sampleRate: Double
    ) -> UInt64? {
        if frames <= 0 || frames > capacityFrames { return nil }

        let start = head.load(ordering: .relaxed)
        let consumed = tail.load(ordering: .acquiring)
        let used = start &- consumed
        let free = UInt64(capacityFrames) &- used
        if UInt64(frames) > free {
            recordDrop(frames: frames)
            return nil
        }

        let pHead = packetHead.load(ordering: .relaxed)
        let pTail = packetTail.load(ordering: .acquiring)
        if pHead &- pTail >= UInt64(packetCapacity) {
            recordDrop(frames: frames)
            return nil
        }

        let packetIndex = Int(pHead & UInt64(packetMask))
        packets[packetIndex] = PacketMeta(
            startFrame: start,
            hostTime: hostTime,
            sampleTime: sampleTime,
            sampleRate: sampleRate,
            frameCount: UInt32(frames)
        )
        return start
    }

    @inline(__always)
    private func publish(start: UInt64, frames: Int) {
        head.store(start &+ UInt64(frames), ordering: .releasing)
        let pHead = packetHead.load(ordering: .relaxed)
        packetHead.store(pHead &+ 1, ordering: .releasing)
    }

    @inline(__always)
    private func recordDrop(frames: Int) {
        let oldFrames = droppedFrames.load(ordering: .relaxed)
        droppedFrames.store(oldFrames &+ UInt64(frames), ordering: .relaxed)
        let oldPackets = droppedPackets.load(ordering: .relaxed)
        droppedPackets.store(oldPackets &+ 1, ordering: .relaxed)
    }

    /// Writes interleaved Float32 audio. Extra channels are ignored; mono is duplicated to stereo.
    @inline(__always)
    func writeInterleaved(
        _ source: UnsafePointer<Float>,
        frames: Int,
        sourceChannels: Int,
        hostTime: UInt64,
        sampleTime: Double,
        sampleRate: Double
    ) {
        guard sourceChannels > 0,
              let start = reserve(frames: frames, hostTime: hostTime, sampleTime: sampleTime, sampleRate: sampleRate)
        else { return }

        let mask = capacityMask
        let channels = sourceChannels
        let second: Int = channels > 1 ? 1 : 0
        var i = 0
        while i < frames {
            let out = Int((start &+ UInt64(i)) & UInt64(mask)) &* 2
            let src = i &* channels
            storage[out] = source[src]
            storage[out &+ 1] = source[src &+ second]
            i &+= 1
        }
        publish(start: start, frames: frames)
    }

    /// Writes two planar Float32 channels as interleaved stereo.
    @inline(__always)
    func writePlanar(
        left: UnsafePointer<Float>,
        right: UnsafePointer<Float>,
        frames: Int,
        hostTime: UInt64,
        sampleTime: Double,
        sampleRate: Double
    ) {
        guard let start = reserve(frames: frames, hostTime: hostTime, sampleTime: sampleTime, sampleRate: sampleRate)
        else { return }

        let mask = capacityMask
        var i = 0
        while i < frames {
            let out = Int((start &+ UInt64(i)) & UInt64(mask)) &* 2
            storage[out] = left[i]
            storage[out &+ 1] = right[i]
            i &+= 1
        }
        publish(start: start, frames: frames)
    }

    // MARK: - Consumer side

    func drain(maxPackets: Int, into output: inout [DrainedAudioPacket]) -> Int {
        var drained = 0
        let mask = capacityMask
        while drained < maxPackets {
            let pHead = packetHead.load(ordering: .acquiring)
            let pTail = packetTail.load(ordering: .relaxed)
            if pTail == pHead { break }

            let meta = packets[Int(pTail & UInt64(packetMask))]
            let frames = Int(meta.frameCount)
            guard frames > 0 else {
                packetTail.store(pTail &+ 1, ordering: .releasing)
                continue
            }

            var samples = [Float](repeating: 0, count: frames * 2)
            samples.withUnsafeMutableBufferPointer { destination in
                var i = 0
                while i < frames {
                    let source = Int((meta.startFrame &+ UInt64(i)) & UInt64(mask)) &* 2
                    destination[i &* 2] = storage[source]
                    destination[i &* 2 &+ 1] = storage[source &+ 1]
                    i &+= 1
                }
            }

            let endFrame = meta.startFrame &+ UInt64(frames)
            tail.store(endFrame, ordering: .releasing)
            packetTail.store(pTail &+ 1, ordering: .releasing)

            output.append(
                DrainedAudioPacket(
                    samples: samples,
                    frameCount: frames,
                    hostTime: meta.hostTime,
                    sampleTime: meta.sampleTime,
                    sampleRate: meta.sampleRate
                )
            )
            drained += 1
        }
        return drained
    }
}
