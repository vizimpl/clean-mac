import SwiftUI
import AppKit
import Charts
import IOKit

/// Monitor systemu: historia (ostatnia godzina), GPU, bateria, procesy – jak iStat Menus.
struct MonitorSample: Identifiable {
    let id: Date
    let cpu: Double          // 0…1
    let mem: Double          // bajty
    let down: Double         // B/s
    let up: Double
    let gpu: Double?         // 0…1
    let temp: Double?        // °C CPU
}

@MainActor
final class MonitorHistory: ObservableObject {
    static let shared = MonitorHistory()
    static let limit = 900           // 1 h przy próbkowaniu co 4 s
    @Published private(set) var samples: [MonitorSample] = []

    func add(_ s: MonitorSample) {
        samples.append(s)
        if samples.count > Self.limit { samples.removeFirst(samples.count - Self.limit) }
    }
}

struct BatteryDetail {
    var cycles: Int?
    var designCapacity: Int?
    var maxCapacity: Int?
    var charge: Int?
    var charging = false
    var externalPower = false
    var temperature: Double?
    var condition: String?
    var health: Double? {
        guard let d = designCapacity, let m = maxCapacity, d > 0 else { return nil }
        return min(1.2, Double(m) / Double(d))
    }
}

struct ProcRow: Identifiable {
    var id: Int32 { pid }
    let pid: Int32
    let cpu: Double
    let mem: Int64
    let name: String
    let user: Bool
}

enum SystemStats {
    /// Obciążenie GPU (Apple silicon): IOAccelerator → PerformanceStatistics → „Device Utilization %”.
    static func gpu() -> Double? {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &it) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(it) }
        var best: Double?
        while case let s = IOIteratorNext(it), s != 0 {
            defer { IOObjectRelease(s) }
            guard let p = IORegistryEntryCreateCFProperty(s, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any],
                  let u = (p["Device Utilization %"] as? NSNumber)?.doubleValue else { continue }
            best = max(best ?? 0, u / 100)
        }
        return best
    }

    static func battery() -> BatteryDetail? {
        let s = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard s != 0 else { return nil }
        defer { IOObjectRelease(s) }
        var props: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(s, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let d = props?.takeRetainedValue() as? [String: Any] else { return nil }
        func int(_ k: String) -> Int? { (d[k] as? NSNumber)?.intValue }
        var b = BatteryDetail()
        b.cycles = int("CycleCount")
        b.designCapacity = int("DesignCapacity")
        b.maxCapacity = int("AppleRawMaxCapacity") ?? int("NominalChargeCapacity")
        b.charge = int("CurrentCapacity")
        if let raw = int("AppleRawCurrentCapacity"), let m = b.maxCapacity, m > 0 { b.charge = Int((Double(raw) / Double(m) * 100).rounded()) }
        b.charging = (d["IsCharging"] as? Bool) ?? false
        b.externalPower = (d["ExternalConnected"] as? Bool) ?? false
        if let t = int("Temperature") { b.temperature = Double(t) / 100 }
        if let h = d["BatteryHealthCondition"] as? String, !h.isEmpty { b.condition = h }
        if (d["BatteryInstalled"] as? Bool) == false { return nil }
        guard let dc = b.designCapacity, dc > 0 else { return nil }
        return b
    }

    /// Procesy wg CPU (ps – bez uprawnień administratora).
    static func processes() -> [ProcRow] {
        let out = Shell.run("/bin/ps", ["-Aceo", "pid=,pcpu=,rss=,uid=,comm="], timeout: 5).out
        let me = getuid()
        return out.split(separator: "\n").compactMap { line in
            let f = line.split(separator: " ", maxSplits: 4, omittingEmptySubsequences: true)
            guard f.count == 5, let pid = Int32(f[0]), let cpu = Double(f[1].replacingOccurrences(of: ",", with: ".")),
                  let rss = Int64(f[2]), let uid = UInt32(f[3]) else { return nil }
            return ProcRow(pid: pid, cpu: cpu, mem: rss * 1024, name: String(f[4]), user: uid == me)
        }
    }
}

@MainActor
final class MonitorVM: ObservableObject {
    @Published var procs: [ProcRow] = []
    @Published var battery: BatteryDetail?
    @Published var byMemory = false
    private var timer: Timer?

    var top: [ProcRow] { Array((byMemory ? procs.sorted { $0.mem > $1.mem } : procs.sorted { $0.cpu > $1.cpu }).prefix(12)) }

    func start() {
        refresh()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { [weak self] _ in Task { @MainActor in self?.refresh() } }
    }

    func stop() { timer?.invalidate(); timer = nil }

    func refresh() {
        Task.detached(priority: .utility) {
            let p = SystemStats.processes(), b = SystemStats.battery()
            await MainActor.run { self.procs = p; self.battery = b }
        }
    }

    func quit(_ p: ProcRow) {
        if let app = NSRunningApplication(processIdentifier: p.pid) { app.terminate() } else { kill(p.pid, SIGTERM) }
        Task { try? await Task.sleep(nanoseconds: 1_500_000_000); refresh() }
    }
}

struct MonitorView: View {
    @ObservedObject var vm: MonitorVM
    @ObservedObject var hist = MonitorHistory.shared
    @EnvironmentObject var disk: DiskMonitor
    @Local private var toQuit: ProcRow?

    var body: some View {
        VStack(spacing: 0) {
            PaneHeader(title: String(localized: "Monitor"), subtitle: String(localized: "Procesor, pamięć, GPU, sieć i temperatury z ostatniej godziny, bateria i procesy.")) { EmptyView() }
            ScrollView {
                VStack(spacing: 14) {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)], spacing: 14) {
                        card(String(localized: "Procesor"), String(format: "%.0f%%", disk.cpu * 100)) {
                            Chart(hist.samples) { AreaMark(x: .value("t", $0.id), y: .value("%", $0.cpu * 100)).foregroundStyle(.blue.gradient) }
                                .chartYScale(domain: 0...100)
                        }
                        card(String(localized: "Pamięć"), Fmt.bytes(Int64(disk.memUsed))) {
                            Chart(hist.samples) { AreaMark(x: .value("t", $0.id), y: .value("GB", $0.mem / 1_073_741_824)).foregroundStyle(.purple.gradient) }
                                .chartYScale(domain: 0...(Double(disk.memTotal) / 1_073_741_824))
                        }
                        card(String(localized: "GPU"), hist.samples.last?.gpu.map { String(format: "%.0f%%", $0 * 100) } ?? "—") {
                            Chart(hist.samples.filter { $0.gpu != nil }) { AreaMark(x: .value("t", $0.id), y: .value("%", ($0.gpu ?? 0) * 100)).foregroundStyle(.orange.gradient) }
                                .chartYScale(domain: 0...100)
                        }
                        card(String(localized: "Sieć"), "↓ \(Fmt.bytes(Int64(disk.netDown)))/s  ↑ \(Fmt.bytes(Int64(disk.netUp)))/s") {
                            Chart(hist.samples) {
                                LineMark(x: .value("t", $0.id), y: .value("MB/s", $0.down / 1_000_000), series: .value("k", "down")).foregroundStyle(.green)
                                LineMark(x: .value("t", $0.id), y: .value("MB/s", $0.up / 1_000_000), series: .value("k", "up")).foregroundStyle(.teal)
                            }
                        }
                        card(String(localized: "Temperatura procesora"), disk.sensors.cpu.map { String(format: "%.0f °C", $0) } ?? "—") {
                            Chart(hist.samples.filter { $0.temp != nil }) { LineMark(x: .value("t", $0.id), y: .value("°C", $0.temp ?? 0)).foregroundStyle(.red.gradient) }
                                .chartYScale(domain: 20...110)
                        }
                        batteryCard
                    }
                    processes
                }
                .padding(.horizontal, 20).padding(.bottom, 20)
            }
        }
        .onAppear { vm.start() }
        .onDisappear { vm.stop() }
        .alert("Zakończyć „\(toQuit?.name ?? "")”?", isPresented: Binding(get: { toQuit != nil }, set: { if !$0 { toQuit = nil } })) {
            Button("Zakończ", role: .destructive) { if let p = toQuit { vm.quit(p) }; toQuit = nil }
            Button("Anuluj", role: .cancel) { toQuit = nil }
        } message: { Text("Niezapisane zmiany w tej aplikacji mogą zostać utracone.") }
    }

    func card<C: View>(_ title: String, _ value: String, @ViewBuilder chart: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                Text(value).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }
            chart()
                .chartXAxis(.hidden)
                .frame(height: 110)
                .overlay { if hist.samples.count < 3 { Text("Zbieranie danych…").font(.caption).foregroundStyle(.secondary) } }
        }
        .padding(14)
        .glassEffect(.regular, in: .rect(cornerRadius: 16))
    }

    var batteryCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Bateria").font(.headline)
            if let b = vm.battery {
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 5) {
                    if let c = b.charge { row(String(localized: "Naładowanie"), "\(c)%" + (b.charging ? " · " + String(localized: "ładowanie") : b.externalPower ? " · " + String(localized: "zasilacz") : "")) }
                    if let h = b.health { row(String(localized: "Kondycja"), String(format: "%.0f%%", h * 100)) }
                    if let m = b.maxCapacity, let d = b.designCapacity { row(String(localized: "Pojemność"), "\(m) / \(d) mAh") }
                    if let c = b.cycles { row(String(localized: "Cykle ładowania"), "\(c)") }
                    if let t = b.temperature { row(String(localized: "Temperatura"), String(format: "%.1f °C", t)) }
                }
                if let h = b.health, h < 0.8 {
                    Label("Kondycja poniżej 80% – bateria może wymagać serwisu.", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(.orange)
                }
            } else {
                Text("Ten Mac nie ma baterii.").foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 110)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .glassEffect(.regular, in: .rect(cornerRadius: 16))
    }

    func row(_ k: String, _ v: String) -> some View {
        GridRow { Text(k).foregroundStyle(.secondary); Text(v).monospacedDigit() }
    }

    var processes: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Procesy").font(.headline)
                Spacer()
                Picker("", selection: $vm.byMemory) {
                    Text("Procesor").tag(false)
                    Text("Pamięć").tag(true)
                }
                .pickerStyle(.segmented).frame(width: 200)
            }
            ForEach(vm.top) { p in
                HStack(spacing: 10) {
                    Text(p.name).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text(String(format: "%.1f%%", p.cpu)).monospacedDigit().frame(width: 70, alignment: .trailing)
                        .foregroundStyle(vm.byMemory ? .secondary : .primary)
                    Text(Fmt.bytes(p.mem)).monospacedDigit().frame(width: 90, alignment: .trailing)
                        .foregroundStyle(vm.byMemory ? .primary : .secondary)
                    Button { toQuit = p } label: { Image(systemName: "xmark.circle") }
                        .buttonStyle(.borderless).help(String(localized: "Zakończ"))
                        .disabled(!p.user || p.pid == getpid())
                }
                .font(.callout)
                Divider()
            }
            Text("Zakończyć można tylko własne procesy. Procesy systemowe są nieaktywne.").font(.caption).foregroundStyle(.secondary)
        }
        .padding(14)
        .glassEffect(.regular, in: .rect(cornerRadius: 16))
    }
}
