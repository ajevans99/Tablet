import Darwin
import Foundation
import os

/// Logging and signposts. The performance harness reads `TABLET_*` lines with `log show`.
nonisolated enum Telemetry {
    static let subsystem = "io.github.ajevans99.Tablet"
    static let logger = Logger(subsystem: subsystem, category: "Tablet")
    static let signposter = OSSignposter(subsystem: subsystem, category: "Grid")

    /// Logs one machine-readable report line: `TABLET_<NAME> {json}`. Keep reports well under 1 KB:
    /// the unified log cuts longer messages, and the harness then can't parse them.
    static func report(_ name: String, _ fields: [String: Any]) {
        let data = (try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys])) ?? Data()
        let json = String(decoding: data, as: UTF8.self)
        logger.notice("TABLET_\(name, privacy: .public) \(json, privacy: .public)")
    }

    /// When the kernel started this process, so launch-to-first-rows includes dyld and app startup.
    static let processStart: Date = {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0 else { return .now }
        let start = info.kp_proc.p_un.__p_starttime
        return Date(timeIntervalSince1970: Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000)
    }()

    static func milliseconds(_ duration: Duration) -> Double {
        let (seconds, attoseconds) = duration.components
        return (Double(seconds) * 1_000 + Double(attoseconds) / 1e15).rounded(toPlaces: 3)
    }
}

extension Double {
    nonisolated func rounded(toPlaces places: Int) -> Double {
        let scale = pow(10, Double(places))
        return (self * scale).rounded() / scale
    }
}
