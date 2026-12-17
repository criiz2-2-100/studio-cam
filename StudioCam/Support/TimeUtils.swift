import CoreMedia
import Foundation

/// Shared clock helpers. All audio and video timestamps are aligned on the Mac's host clock.
enum HostClock {
    static let clock = CMClockGetHostTimeClock()

    static func now() -> CMTime {
        CMClockGetTime(clock)
    }

    static func fromHostTicks(_ ticks: UInt64) -> CMTime {
        CMClockMakeHostTimeFromSystemUnits(ticks)
    }

    static func seconds(_ time: CMTime) -> Double {
        let value = CMTimeGetSeconds(time)
        return value.isFinite ? value : 0
    }
}

extension CMTime {
    var safeSeconds: Double {
        let value = CMTimeGetSeconds(self)
        return value.isFinite ? value : 0
    }
}

enum Timecode {
    static func string(_ seconds: TimeInterval) -> String {
        let totalTenths = max(0, Int((seconds * 10).rounded(.down)))
        let hours = totalTenths / 36_000
        let minutes = (totalTenths % 36_000) / 600
        let secs = (totalTenths % 600) / 10
        let tenths = totalTenths % 10
        if hours > 0 {
            return String(format: "%d:%02d:%02d.%d", hours, minutes, secs, tenths)
        }
        return String(format: "%02d:%02d.%d", minutes, secs, tenths)
    }
}
