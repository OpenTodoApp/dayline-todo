import Foundation

#if os(macOS)
import Darwin
#endif

enum ProcessMemory {
    /// Only macOS exposes proc_pid_rusage. Other platforms can still check payload sizes.
    static func footprint() -> UInt64? {
        #if os(macOS)
        var info = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0)
            }
        }
        return result == 0 ? info.ri_phys_footprint : nil
        #else
        return nil
        #endif
    }

    static func megabytes(_ value: UInt64?, since start: UInt64?) -> String {
        guard let value, let start else { return "n/a" }
        return String(format: "%.1f", (Double(value) - Double(start)) / 1_048_576)
    }
}
