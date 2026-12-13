import Foundation
import IOKit

/// Temperatury (czujniki HID Apple Silicon) i wentylatory (SMC) – wyłącznie odczyt.
struct SensorReading {
    var cpu: Double?          // °C – średnia z czujników rdzeni (tdie)
    var cpuMax: Double?       // °C – najgorętszy rdzeń
    var ssd: Double?          // °C – NAND
    var battery: Double?      // °C
    var fans: [Int] = []      // obr./min
    var fansMax: [Int] = []
}

enum Sensors {
    // MARK: Temperatury (IOHIDEventSystemClient – prywatne API, ładowane dynamicznie)

    private typealias CreateFn = @convention(c) (CFAllocator?) -> Unmanaged<AnyObject>?
    private typealias SetMatchingFn = @convention(c) (AnyObject, CFDictionary) -> Int32
    private typealias CopyServicesFn = @convention(c) (AnyObject) -> Unmanaged<CFArray>?
    private typealias CopyPropertyFn = @convention(c) (AnyObject, CFString) -> Unmanaged<AnyObject>?
    private typealias CopyEventFn = @convention(c) (AnyObject, Int64, Int32, Int64) -> Unmanaged<AnyObject>?
    private typealias GetFloatFn = @convention(c) (AnyObject, Int32) -> Double

    private struct HID {
        let create: CreateFn, setMatching: SetMatchingFn, copyServices: CopyServicesFn
        let copyProperty: CopyPropertyFn, copyEvent: CopyEventFn, getFloat: GetFloatFn
    }

    private static let hid: HID? = {
        guard let h = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY) else { return nil }
        func f<T>(_ n: String, _: T.Type) -> T? { dlsym(h, n).map { unsafeBitCast($0, to: T.self) } }
        guard let a = f("IOHIDEventSystemClientCreate", CreateFn.self),
              let b = f("IOHIDEventSystemClientSetMatching", SetMatchingFn.self),
              let c = f("IOHIDEventSystemClientCopyServices", CopyServicesFn.self),
              let d = f("IOHIDServiceClientCopyProperty", CopyPropertyFn.self),
              let e = f("IOHIDServiceClientCopyEvent", CopyEventFn.self),
              let g = f("IOHIDEventGetFloatValue", GetFloatFn.self) else { return nil }
        return HID(create: a, setMatching: b, copyServices: c, copyProperty: d, copyEvent: e, getFloat: g)
    }()

    private static let lock = NSLock()
    nonisolated(unsafe) private static var client: AnyObject?

    /// Wszystkie czujniki temperatury: nazwa → °C.
    static func temperatures() -> [String: Double] {
        guard let hid else { return [:] }
        lock.lock(); defer { lock.unlock() }
        if client == nil {
            guard let c = hid.create(kCFAllocatorDefault)?.takeRetainedValue() else { return [:] }
            let match = ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 5] as CFDictionary
            _ = hid.setMatching(c, match)
            client = c
        }
        guard let c = client, let services = hid.copyServices(c)?.takeRetainedValue() as? [AnyObject] else { return [:] }
        let kTemperature: Int64 = 15
        var out: [String: Double] = [:]
        for s in services {
            guard let name = hid.copyProperty(s, "Product" as CFString)?.takeRetainedValue() as? String,
                  let ev = hid.copyEvent(s, kTemperature, 0, 0)?.takeRetainedValue() else { continue }
            let v = hid.getFloat(ev, Int32(kTemperature << 16))
            if v > 0, v < 130 { out[name] = v }
        }
        return out
    }

    // MARK: Wentylatory (AppleSMC)

    private static func fourCC(_ s: String) -> UInt32 { s.utf8.reduce(0) { $0 << 8 | UInt32($1) } }

    /// Odczyt klucza SMC: (typ, bajty). Struktura SMCKeyData ma 80 bajtów:
    /// key@0, keyInfo.dataSize@28, keyInfo.dataType@32, result@40, data8@42, bytes@48.
    private static func smcRead(_ conn: io_connect_t, _ key: String) -> (type: String, bytes: [UInt8])? {
        func call(_ input: [UInt8]) -> [UInt8]? {
            var out = [UInt8](repeating: 0, count: 80)
            var outSize = 80
            let kr = input.withUnsafeBytes { ip in
                out.withUnsafeMutableBytes { op in
                    IOConnectCallStructMethod(conn, 2, ip.baseAddress, 80, op.baseAddress, &outSize)
                }
            }
            return kr == KERN_SUCCESS && out[40] == 0 ? out : nil
        }
        func put32(_ b: inout [UInt8], _ at: Int, _ v: UInt32) { withUnsafeBytes(of: v) { for i in 0..<4 { b[at + i] = $0[i] } } }
        func get32(_ b: [UInt8], _ at: Int) -> UInt32 { b[at..<at + 4].withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) } }

        var inp = [UInt8](repeating: 0, count: 80)
        put32(&inp, 0, fourCC(key)); inp[42] = 9                       // kSMCGetKeyInfo
        guard let info = call(inp) else { return nil }
        let size = Int(get32(info, 28)), type = get32(info, 32)
        guard size > 0, size <= 32 else { return nil }
        put32(&inp, 28, UInt32(size)); inp[42] = 5                      // kSMCReadKey
        guard let data = call(inp) else { return nil }
        let t = String(bytes: [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: type >> $0) }, encoding: .ascii) ?? ""
        return (t, Array(data[48..<48 + size]))
    }

    private static func smcNumber(_ conn: io_connect_t, _ key: String) -> Double? {
        guard let (t, b) = smcRead(conn, key) else { return nil }
        switch t {
        case "flt ": return b.count >= 4 ? Double(b.withUnsafeBytes { $0.loadUnaligned(as: Float.self) }) : nil
        case "fpe2": return b.count >= 2 ? Double((UInt16(b[0]) << 8) | UInt16(b[1])) / 4 : nil
        case "ui8 ": return b.first.map(Double.init)
        case "ui16": return b.count >= 2 ? Double((UInt16(b[0]) << 8) | UInt16(b[1])) : nil
        default: return nil
        }
    }

    /// Obroty wentylatorów (aktualne, maksymalne). Pusto, gdy Mac nie ma wentylatora.
    static func fans() -> (current: [Int], max: [Int]) {
        let svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard svc != 0 else { return ([], []) }
        defer { IOObjectRelease(svc) }
        var conn: io_connect_t = 0
        guard IOServiceOpen(svc, mach_task_self_, 0, &conn) == KERN_SUCCESS else { return ([], []) }
        defer { IOServiceClose(conn) }
        let n = Int(smcNumber(conn, "FNum") ?? 0)
        var cur: [Int] = [], mx: [Int] = []
        for i in 0..<min(n, 4) {
            cur.append(Int(smcNumber(conn, "F\(i)Ac") ?? 0))
            mx.append(Int(smcNumber(conn, "F\(i)Mx") ?? 0))
        }
        return (cur, mx)
    }

    // MARK: Podsumowanie

    static func read() -> SensorReading {
        let t = temperatures()
        func avg(_ v: [Double]) -> Double? { v.isEmpty ? nil : v.reduce(0, +) / Double(v.count) }
        // rdzenie: „PMU tdie…”, „PMU2 tdie…” (M1–M4); zapasowo „tp…” / „SOC”
        var cores = t.filter { $0.key.contains("tdie") }.map(\.value)
        if cores.isEmpty { cores = t.filter { $0.key.localizedCaseInsensitiveContains("soc") || $0.key.hasPrefix("pACC") || $0.key.hasPrefix("eACC") }.map(\.value) }
        let f = fans()
        return SensorReading(cpu: avg(cores), cpuMax: cores.max(),
                             ssd: avg(t.filter { $0.key.localizedCaseInsensitiveContains("NAND") }.map(\.value)),
                             battery: avg(t.filter { $0.key.localizedCaseInsensitiveContains("battery") }.map(\.value)),
                             fans: f.current, fansMax: f.max)
    }
}
