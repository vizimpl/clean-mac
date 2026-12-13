import SwiftUI
import AppKit
import Darwin

struct ProcInfo: Identifiable {
    var id: pid_t { pid }
    let pid: pid_t
    let name: String
    let bundleURL: URL?
    let memory: UInt64
    let app: NSRunningApplication
}

struct BatteryInfo {
    let cycles: Int
    let health: Double      // 0…1 – pojemność względem fabrycznej
    let charging: Bool
    let percent: Int
}

enum Health {
    /// Aplikacje z największym zużyciem pamięci (jak w Monitorze aktywności – „footprint”).
    static func topApps(limit: Int = 6) -> [ProcInfo] {
        var out: [ProcInfo] = []
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            var info = rusage_info_v4()
            let r = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(app.processIdentifier, RUSAGE_INFO_V4, $0) }
            }
            guard r == 0 else { continue }
            out.append(ProcInfo(pid: app.processIdentifier, name: app.localizedName ?? "?", bundleURL: app.bundleURL,
                                memory: info.ri_phys_footprint, app: app))
        }
        return Array(out.sorted { $0.memory > $1.memory }.prefix(limit))
    }

    private static let batteryLock = NSLock()
    nonisolated(unsafe) private static var batteryCache: (value: BatteryInfo?, at: Date)?

    /// Stan baterii odświeżany co 5 minut (na Macu bez baterii nie uruchamiamy ioreg co kilka sekund).
    static func batteryCached() -> BatteryInfo? {
        batteryLock.lock(); defer { batteryLock.unlock() }
        if let c = batteryCache, Date().timeIntervalSince(c.at) < 300 { return c.value }
        let v = battery()
        batteryCache = (v, Date())
        return v
    }

    static func battery() -> BatteryInfo? {
        let r = Shell.run("/usr/sbin/ioreg", ["-rn", "AppleSmartBattery", "-a"], timeout: 5)
        guard let data = r.out.data(using: .utf8),
              let arr = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [[String: Any]],
              let d = arr.first,
              let design = d["DesignCapacity"] as? Int, design > 0 else { return nil }
        let maxCap = (d["AppleRawMaxCapacity"] as? Int) ?? (d["NominalChargeCapacity"] as? Int) ?? design
        return BatteryInfo(cycles: d["CycleCount"] as? Int ?? 0,
                           health: min(1, Double(maxCap) / Double(design)),
                           charging: d["IsCharging"] as? Bool ?? false,
                           percent: d["CurrentCapacity"] as? Int ?? 0)
    }

    /// Łączna liczba bajtów odebranych/wysłanych przez interfejsy sieciowe (bez loopback).
    static func networkBytes() -> (rx: UInt64, tx: UInt64) {
        var rx: UInt64 = 0, tx: UInt64 = 0
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return (0, 0) }
        defer { freeifaddrs(ifaddr) }
        var p: UnsafeMutablePointer<ifaddrs>? = first
        while let cur = p {
            let a = cur.pointee
            if let addr = a.ifa_addr, addr.pointee.sa_family == UInt8(AF_LINK), (a.ifa_flags & UInt32(IFF_LOOPBACK)) == 0,
               let data = a.ifa_data?.assumingMemoryBound(to: if_data.self) {
                rx += UInt64(data.pointee.ifi_ibytes)
                tx += UInt64(data.pointee.ifi_obytes)
            }
            p = a.ifa_next
        }
        return (rx, tx)
    }
}
