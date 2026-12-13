import SwiftUI
import AppKit
import Combine

@main
struct Main {
    static func main() {
        AppLanguage.apply()
        migrateOldPrefs()
        if CommandLine.arguments.contains("--auto") {
            AutoClean.runHeadless()
            exit(0)
        }
        if CommandLine.arguments.contains("--scan") {
            // podgląd w terminalu – niczego nie usuwa
            var total: Int64 = 0
            let verbose = CommandLine.arguments.contains("-v")
            for def in Categories.all + ResolveClean.categories + PrivacyClean.categories {
                let items = def.scan()
                let s = items.reduce(0) { $0 + $1.size }
                total += s
                print("\(def.title): \(Fmt.bytes(s)) (\(items.count) poz., zaznaczone \(Fmt.bytes(items.filter(\.selected).reduce(0) { $0 + $1.size })))")
                if verbose { for i in items.prefix(12) { print("   [\(i.selected ? "x" : " ")] \(i.name) – \(Fmt.bytes(i.size)) · \(i.mode.rawValue)") } }
            }
            let st = Startup.load()
            print("Elementy startowe: \(st.count), uszkodzone: \(st.filter(\.broken).map(\.label))")
            print("RAZEM: \(Fmt.bytes(total)) · wolne: \(Fmt.bytes(Disk.info().freeWithPurgeable)) · FDA: \(FS.hasFullDiskAccess)")
            exit(0)
        }
        if let i = CommandLine.arguments.firstIndex(of: "--lang-test"), i + 1 < CommandLine.arguments.count {
            // tylko na kopii w katalogu tymczasowym – odmawia pracy na /Applications
            let u = URL(fileURLWithPath: CommandLine.arguments[i + 1])
            let tmp = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath().path
            let real = u.resolvingSymlinksInPath().path
            guard real.hasPrefix(tmp) || real.hasPrefix("/private/tmp/") else { print("tylko kopia w katalogu tymczasowym"); exit(1) }
            print("usunięto folderów językowych: \(Languages.stripCopy(u))")
            exit(0)
        }
        if CommandLine.arguments.contains("--lang-info") {
            // diagnostyka języka interfejsu – niczego nie zmienia
            print("system: \(AppLanguage.systemLanguages.prefix(3)) → wybrany: \(AppLanguage.chosen) · locale: \(AppLanguage.locale.identifier)")
            print("bundle: \(Bundle.main.preferredLocalizations)")
            print(String(localized: "Skanuj i wyczyść") + " | " + String(localized: "Wolne miejsce: \(Fmt.bytes(5_000_000_000))") + " | " + Fmt.date(Date()))
            exit(0)
        }
        if CommandLine.arguments.contains("--engine-test") {
            let ok = MainActor.assumeIsolated { EngineTest.run() }
            print(ok ? "WYNIK: wszystkie testy przeszły" : "WYNIK: są błędy")
            exit(ok ? 0 : 1)
        }
        if CommandLine.arguments.contains("--selftest") {
            selfTest()
            exit(0)
        }
        CzystyDyskApp.main()
    }

    /// Test diagnostyczny (tylko odczyt) – nic nie usuwa.
    static func selfTest() {
        let ss = SecurityStatus.read()
        print("zabezpieczenia: SIP \(ss.sip.map(String.init) ?? "?") · Gatekeeper \(ss.gatekeeper.map(String.init) ?? "?") · FileVault \(ss.fileVault.map(String.init) ?? "?") · zapora \(ss.firewall.map(String.init) ?? "?") · aktualizacje \(ss.autoSecurityUpdates.map(String.init) ?? "?") · XProtect \(ss.xprotectVersion ?? "?") (\(Fmt.date(ss.xprotectDate)))")
        let t0p = Date()
        let pr = Protection.scan { _ in }
        print("ochrona: \(pr.findings.count) znalezisk w \(String(format: "%.1f", Date().timeIntervalSince(t0p))) s, rozszerzeń przeglądarek: \(pr.extensions.count)")
        for f in pr.findings { print("   [\(f.severity == .high ? "!!" : "? ")] \(f.title) – \(f.reason)") }
        let tcc = TCC.load()
        print("uprawnienia TCC: \(tcc.map { "\($0.count) wpisów" } ?? "brak dostępu (FDA)")")
        if let w = WiFi.interface { print("Wi-Fi \(w): \(WiFi.preferred(w).count) zapamiętanych sieci") }
        let relSem = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var rel: AppRelease?
        Task.detached { rel = await SelfUpdate.fetchLatest(); relSem.signal() }
        _ = relSem.wait(timeout: .now() + 20)
        print("GitHub: najnowsze wydanie \(rel?.version ?? "brak odpowiedzi") · zainstalowana \(SelfUpdate.current) · nowsza: \(rel.map { SelfUpdate.isNewer($0.version, than: SelfUpdate.current) } ?? false)")
        if Homebrew.brew != nil {
            print("Homebrew: nieaktualne \(Homebrew.outdated().count) · brew cleanup zwolni \(Fmt.bytes(Homebrew.cleanupEstimate())) · aplikacje z cask: \(Homebrew.caskApps().count)")
        }
        let ua = Assistant.unusedLargeApps()
        print("asystent: aplikacje nieużywane 180 dni i > 500 MB: \(ua.0) (\(Fmt.bytes(ua.1))) · Kosz: \(Fmt.bytes(FS.size(of: FS.h(".Trash"))))")
        var t0 = Date()
        for r in Cloud.roots() {
            let (p, f) = Cloud.scan(r)
            print("chmura: \(p.name.components(separatedBy: " (").first ?? "") · lokalnie \(p.localCount) (\(Fmt.bytes(p.local))) · tylko w chmurze \(p.cloudOnly) · największy \(f.first.map { Fmt.bytes($0.size) } ?? "—")")
        }
        print(String(format: "chmura: skan %.1f s", Date().timeIntervalSince(t0)))
        print("GPU: \(SystemStats.gpu().map { String(format: "%.0f%%", $0 * 100) } ?? "brak odczytu") · procesy: \(SystemStats.processes().count)")
        if let b = SystemStats.battery() { print("bateria: cykle \(b.cycles ?? -1), kondycja \(b.health.map { String(format: "%.0f%%", $0 * 100) } ?? "?"), naładowanie \(b.charge ?? -1)%") } else { print("bateria: brak") }
        t0 = Date()
        let (dt, dp) = FS.sizeBreakdown(of: FS.lib(""))
        print(String(format: "mapa: ~/Library %@, %d elementów drugiego poziomu, %.1f s", Fmt.bytes(dt), dp.count, Date().timeIntervalSince(t0)))
        for r in RuleEngine.defaults() { let m = RuleEngine.matches(r); print("reguła „\(r.name)”: \(m.count) (\(Fmt.bytes(m.reduce(0) { $0 + $1.size })))") }
        let dg = DefaultApps.groups()
        print("domyślne aplikacje: \(dg.map { $0.1.count }.reduce(0, +)) typów · " + dg.flatMap(\.1).prefix(4).map { "\($0.label) → \($0.current.map(DefaultAppsVM.name) ?? "–")" }.joined(separator: ", "))
        let sr = Sensors.read()
        print("czujniki: CPU \(sr.cpu.map { String(format: "%.0f", $0) } ?? "–") °C (maks. \(sr.cpuMax.map { String(format: "%.0f", $0) } ?? "–")), SSD \(sr.ssd.map { String(format: "%.0f", $0) } ?? "–") °C, wentylatory \(sr.fans)/\(sr.fansMax)")
        for rec in [false, true] {
            let hv = MainActor.assumeIsolated { () -> HiddenFilesVM in let v = HiddenFilesVM(); v.recursive = rec; v.scan(); return v }
            let t0 = Date()
            while MainActor.assumeIsolated({ hv.scanning }) && Date().timeIntervalSince(t0) < 120 { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
            let (n, tot, imp, junk) = MainActor.assumeIsolated { (hv.items.count, hv.total, hv.items.filter(\.isImportant).count, hv.items.filter(\.isJunk).count) }
            print("ukryte w ~ \(rec ? "(z podfolderami)" : ""): \(n) · \(Fmt.bytes(tot)) · ważne \(imp) · zbędne \(junk) · \(String(format: "%.1f", Date().timeIntervalSince(t0))) s")
        }
        for p in ["Library/Caches", "Movies", "Library/Application Support"] {
            let u = FS.h(p)
            let t0 = Date()
            let s = FS.size(of: u)
            let dt = Date().timeIntervalSince(t0)
            let du = Shell.run("/usr/bin/du", ["-sk", u.path]).out.split(separator: "\t").first.flatMap { Int64($0) }.map { $0 * 1024 } ?? -1
            print("rozmiar ~/\(p): \(Fmt.bytes(s)) w \(String(format: "%.2f", dt)) s · du: \(Fmt.bytes(du))")
        }
        // siatka bezpieczeństwa: trwałe usunięcie w ~/Documents musi zostać odrzucone
        let probe = FS.h("Documents/.czystydysk-test-\(getpid())")
        try? "test".write(to: probe, atomically: true, encoding: .utf8)
        let r = FS.delete(probe, mode: .permanent)
        print("ochrona plików użytkownika: \(!r.ok && FS.exists(probe) ? "OK (odmowa trwałego usunięcia)" : "BŁĄD")")
        try? FileManager.default.removeItem(at: probe)
        print("klasyfikacja: Biurko=\(Safety.isUserContent(FS.h("Desktop/x.png"))) Caches=\(Safety.isUserContent(FS.lib("Caches/x"))) Kosz=\(Safety.isUserContent(FS.h(".Trash/x")))")
        let st = Startup.load()
        print("startowe: \(st.count), niepodpisane: \(st.filter { $0.signed == false }.map(\.label)), uszkodzone: \(st.filter(\.broken).count)")
        let ext = Extensions.files() + Extensions.appExtensions()
        print("rozszerzenia: \(ext.count) → " + Dictionary(grouping: ext, by: \.group).map { "\($0.key): \($0.value.count)" }.sorted().joined(separator: "; "))
        print("top RAM: " + Health.topApps(limit: 4).map { "\($0.name) \(Fmt.bytes(Int64($0.memory)))" }.joined(separator: ", "))
        print("bateria: \(Health.battery().map { "\(Int($0.health * 100))%, \($0.cycles) cykli" } ?? "brak")")
        let sem = DispatchSemaphore(value: 0)
        Task {
            var n = 0
            for u in Updates.allApps() where (Bundle(url: u)?.infoDictionary?["SUFeedURL"] as? String) != nil {
                n += 1
                if let up = await Updates.check(u) { print("aktualizacja: \(up.name) \(up.current) → \(up.latest)") }
            }
            print("sprawdzono kanałów Sparkle: \(n)")
            sem.signal()
        }
        sem.wait()
        let prefs = Categories.base.first { $0.id == "brokenPrefs" }!.scan()
        print("uszkodzone plist: \(prefs.map(\.name))")
        let inst = Categories.base.first { $0.id == "installers" }!.scan()
        print("instalatory: " + inst.map { "\($0.name) \(Fmt.bytes($0.size))" }.joined(separator: ", "))
    }

    /// Przeniesienie ustawień ze starego identyfikatora (pl.czystydysk.app → pl.vizim.czystydysk).
    static func migrateOldPrefs() {
        let d = UserDefaults.standard
        guard !d.bool(forKey: "migratedFromOldId"), let old = UserDefaults(suiteName: "pl.czystydysk.app") else { return }
        for k in ["totalFreed", "autoEnabled", "autoWeekly", "autoAgeDays", "autoDev", "autoXcode", "autoResolve", "lowSpaceGB", "showMenuBar"] {
            if let v = old.object(forKey: k), d.object(forKey: k) == nil { d.set(v, forKey: k) }
        }
        d.set(true, forKey: "migratedFromOldId")
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) { Notifier.shared.install() }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !Prefs.bool("showMenuBar", true)
    }
}

struct CzystyDyskApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var disk = DiskMonitor()
    @StateObject private var cleanup = CleanupVM(categories: Categories.all)
    @StateObject private var extras = Extras()
    @StateObject private var large = LargeFilesVM()
    @StateObject private var uninstaller = UninstallerVM()
    @StateObject private var dups = DuplicatesVM()
    @StateObject private var space = SpaceVM()
    @AppStorage("showMenuBar") private var showMenuBar = true

    var body: some Scene {
        Window(kAppName, id: "main") {
            ContentView()
                .environmentObject(disk)
                .environmentObject(cleanup)
                .environmentObject(large)
                .environmentObject(uninstaller)
                .environmentObject(dups)
                .environmentObject(space)
                .environmentObject(extras)
                .environment(\.locale, AppLanguage.locale)
                .frame(minWidth: 1000, minHeight: 660)
        }
        .defaultSize(width: 1120, height: 740)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("O programie \(kAppName)") { showAbout() }
            }
            CommandGroup(replacing: .help) {
                Link("\(kAuthor) – www.vizim.pl", destination: kAuthorURL)
            }
        }

        MenuBarExtra(isInserted: $showMenuBar) {
            MenuContent().environmentObject(disk).environment(\.locale, AppLanguage.locale)
        } label: {
            Label(disk.shortFree, systemImage: "internaldrive")
                .labelStyle(.titleAndIcon)
        }
    }
}

/// Modele dodatkowych zakładek (żeby zachowywały stan przy przełączaniu).
@MainActor
final class Extras: ObservableObject {
    let resolve = CleanupVM(categories: ResolveClean.categories)
    let privacy = CleanupVM(categories: PrivacyClean.categories)
    let startup = StartupVM()
    let photos = SimilarPhotosVM()
    let maintenance = MaintenanceVM()
    let updates = UpdatesVM()
    let extensions = ExtensionsVM()
    let hidden = HiddenFilesVM()
    let downloads = DownloadsVM()
    let protection = ProtectionVM()
    let permissions = PermissionsVM()
    let defaultApps = DefaultAppsVM()
    let cloud = CloudVM()
    let rules = RulesVM()
    let monitor = MonitorVM()
}

func showAbout() {
    let credits = NSMutableAttributedString(string: String(localized: "Autor: \(kAuthor)\n"), attributes: [
        .font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: NSColor.labelColor])
    credits.append(NSAttributedString(string: "www.vizim.pl", attributes: [
        .link: kAuthorURL, .font: NSFont.systemFont(ofSize: 12)]))
    let p = NSMutableParagraphStyle(); p.alignment = .center
    credits.addAttribute(.paragraphStyle, value: p, range: NSRange(location: 0, length: credits.length))
    NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
    NSApp.activate(ignoringOtherApps: true)
}

// MARK: - Monitor dysku, pamięci i procesora

@MainActor
final class DiskMonitor: ObservableObject {
    @Published var info = Disk.info()
    @Published var busy = false
    @Published var memUsed: UInt64 = 0
    @Published var cpu: Double = 0
    @Published var netDown: Double = 0   // B/s
    @Published var netUp: Double = 0
    @Published var sensors = SensorReading()
    @Published var appUpdate: AppRelease?
    @Published var updateChecking = false
    @Published var updateChecked: Date? = UserDefaults.standard.object(forKey: SelfUpdate.lastKey) as? Date
    private var sensorTick = 0
    private var lastNet: (rx: UInt64, tx: UInt64, at: Date)?
    let memTotal = ProcessInfo.processInfo.physicalMemory
    private var timer: Timer?
    private var fastTimer: Timer?
    private var lastTicks: (busy: UInt64, total: UInt64)?

    init() {
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.refresh(); TrashWatcher.shared.start()
                Assistant.shared.tick(memTotal: self.memTotal)
                RuleEngine.tick()
                self.checkSelfUpdate()
            }
        }
        TrashWatcher.shared.start()
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            self.checkSelfUpdate()
        }
        fastTimer = Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.sampleSystem() }
        }
        sampleSystem()
    }

    func sampleSystem() {
        // czujniki (~40 ms) – w tle, co drugi takt (8 s)
        if sensorTick % 2 == 0 {
            DispatchQueue.global(qos: .utility).async {
                let r = Sensors.read()
                DispatchQueue.main.async { self.sensors = r }
            }
        }
        sensorTick += 1
        let n = Health.networkBytes()
        let now = Date()
        if let l = lastNet, n.rx >= l.rx, n.tx >= l.tx {
            let dt = max(0.5, now.timeIntervalSince(l.at))
            netDown = Double(n.rx - l.rx) / dt
            netUp = Double(n.tx - l.tx) / dt
        }
        lastNet = (n.rx, n.tx, now)
        // pamięć jak w Monitorze aktywności: pamięć aplikacji + przewodowa + skompresowana
        var vm = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let r = withUnsafeMutablePointer(to: &vm) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) }
        }
        if r == KERN_SUCCESS {
            let page = UInt64(vm_kernel_page_size)
            let app = UInt64(vm.internal_page_count) - min(UInt64(vm.internal_page_count), UInt64(vm.purgeable_count))
            memUsed = (app + UInt64(vm.wire_count) + UInt64(vm.compressor_page_count)) * page
        }
        var load = host_cpu_load_info()
        var c2 = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.size / MemoryLayout<integer_t>.size)
        let r2 = withUnsafeMutablePointer(to: &load) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(c2)) { host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &c2) }
        }
        if r2 == KERN_SUCCESS {
            let user = UInt64(load.cpu_ticks.0), sys = UInt64(load.cpu_ticks.1), idle = UInt64(load.cpu_ticks.2), nice = UInt64(load.cpu_ticks.3)
            let busy = user + sys + nice, total = busy + idle
            if let last = lastTicks, total > last.total {
                cpu = Double(busy - last.busy) / Double(total - last.total)
            }
            lastTicks = (busy, total)
        }
        let gpu = SystemStats.gpu()
        MonitorHistory.shared.add(MonitorSample(id: now, cpu: cpu, mem: Double(memUsed), down: netDown, up: netUp, gpu: gpu, temp: sensors.cpu))
    }

    func freeRAM() {
        busy = true
        let before = memUsed
        DispatchQueue.global().async {
            let ok = Shell.appleScript("do shell script \"/usr/sbin/purge\" with administrator privileges")
            DispatchQueue.main.async {
                self.sampleSystem()
                self.busy = false
                if ok {
                    let diff = Int64(before) - Int64(self.memUsed)
                    Shell.notify(kAppName, String(localized: "Zwolniono pamięć RAM\(diff > 0 ? ": \(Fmt.bytes(diff))" : ""). Zajęte: \(Fmt.bytes(Int64(self.memUsed)))."))
                }
            }
        }
    }

    var shortFree: String {
        let gb = Double(info.freeWithPurgeable) / 1_000_000_000
        return gb >= 100 ? String(format: "%.0f GB", gb) : String(format: "%.1f GB", gb)
    }

    func refresh() { info = Disk.info() }

    /// Nowa wersja Czystego Dysku na GitHubie – raz na dobę (lub na żądanie).
    func checkSelfUpdate(force: Bool = false) {
        guard force || (UserDefaults.standard.object(forKey: SelfUpdate.enabledKey) as? Bool ?? true) else { return }
        let last = UserDefaults.standard.object(forKey: SelfUpdate.lastKey) as? Date ?? .distantPast
        guard force || Date().timeIntervalSince(last) > 86_400, !updateChecking else { return }
        updateChecking = true
        Task {
            let r = await SelfUpdate.fetchLatest()
            self.updateChecking = false
            guard let r else { return }
            let now = Date()
            UserDefaults.standard.set(now, forKey: SelfUpdate.lastKey)
            self.updateChecked = now
            self.appUpdate = SelfUpdate.isNewer(r.version, than: SelfUpdate.current) ? r : nil
        }
    }

    func quickClean() {
        busy = true
        Task.detached(priority: .utility) {
            let freed = AutoClean.run(ageDays: 3, includeDev: false, includeXcode: false)
            await MainActor.run {
                Prefs.totalFreed += freed
                self.refresh()
                self.busy = false
                Shell.notify(kAppName, String(localized: "Szybkie sprzątanie: zwolniono \(Fmt.bytes(freed)). Wolne: \(Fmt.bytes(self.info.freeWithPurgeable))."))
            }
        }
    }
}

// MARK: - Nawigacja

enum Pane: String, CaseIterable, Identifiable {
    case overview, cleanup, privacy, resolve, downloads, cloud, rules, monitor, large, duplicates, photos, space, hidden, uninstall, updates, startup, extensions, maintenance, protection, permissions, defaultApps, settings
    var id: String { rawValue }
    var title: String {
        switch self {
        case .overview: String(localized: "Przegląd")
        case .cleanup: String(localized: "Sprzątanie")
        case .privacy: String(localized: "Prywatność")
        case .resolve: String(localized: "DaVinci Resolve")
        case .photos: String(localized: "Podobne zdjęcia")
        case .updates: String(localized: "Aktualizacje")
        case .extensions: String(localized: "Rozszerzenia")
        case .maintenance: String(localized: "Konserwacja")
        case .startup: String(localized: "Elementy startowe")
        case .large: String(localized: "Duże i stare pliki")
        case .uninstall: String(localized: "Deinstalator")
        case .duplicates: String(localized: "Duplikaty")
        case .space: String(localized: "Mapa miejsca")
        case .hidden: String(localized: "Ukryte pliki")
        case .downloads: String(localized: "Pobrane")
        case .cloud: String(localized: "Chmura")
        case .rules: String(localized: "Reguły folderów")
        case .monitor: String(localized: "Monitor")
        case .protection: String(localized: "Ochrona")
        case .permissions: String(localized: "Uprawnienia i Wi-Fi")
        case .defaultApps: String(localized: "Domyślne aplikacje")
        case .settings: String(localized: "Ustawienia")
        }
    }
    var icon: String {
        switch self {
        case .overview: "gauge.with.dots.needle.50percent"
        case .cleanup: "sparkles"
        case .privacy: "hand.raised.fill"
        case .resolve: "film.stack"
        case .photos: "photo.on.rectangle.angled"
        case .updates: "arrow.down.circle"
        case .extensions: "puzzlepiece.extension"
        case .maintenance: "wrench.and.screwdriver"
        case .startup: "power"
        case .large: "doc.badge.clock"
        case .uninstall: "xmark.app"
        case .duplicates: "doc.on.doc"
        case .space: "chart.pie"
        case .hidden: "eye.slash"
        case .downloads: "tray.and.arrow.down"
        case .cloud: "icloud.and.arrow.down"
        case .rules: "wand.and.sparkles"
        case .monitor: "waveform.path.ecg"
        case .protection: "checkmark.shield"
        case .permissions: "hand.raised.square"
        case .defaultApps: "app.badge.checkmark"
        case .settings: "gearshape"
        }
    }
}

struct ContentView: View {
    @Local private var pane: Pane? = .overview
    @EnvironmentObject var disk: DiskMonitor
    @EnvironmentObject var cleanup: CleanupVM
    @EnvironmentObject var extras: Extras

    var body: some View {
        NavigationSplitView {
            List(selection: $pane) {
                Section("Sprzątanie") {
                    ForEach([Pane.overview, .cleanup, .privacy] + (Resolve.installedAtLaunch ? [.resolve] : [])) { p in
                        Label(p.title, systemImage: p.icon).tag(p)
                    }
                }
                Section("Pliki") {
                    ForEach([Pane.downloads, .cloud, .large, .duplicates, .photos, .space, .hidden, .rules]) { p in Label(p.title, systemImage: p.icon).tag(p) }
                }
                Section("Ochrona") {
                    ForEach([Pane.protection, .permissions]) { p in Label(p.title, systemImage: p.icon).tag(p) }
                }
                Section("System") {
                    ForEach([Pane.monitor, .uninstall, .updates, .startup, .extensions, .defaultApps, .maintenance]) { p in Label(p.title, systemImage: p.icon).tag(p) }
                }
                Section {
                    Label(Pane.settings.title, systemImage: Pane.settings.icon).tag(Pane.settings)
                }
            }
            .navigationSplitViewColumnWidth(min: 210, ideal: 230)
            .safeAreaInset(edge: .bottom) {
                VStack(alignment: .leading, spacing: 6) {
                    UsageBar(info: disk.info).frame(height: 8)
                    Text("Wolne \(Fmt.bytes(disk.info.freeWithPurgeable)) z \(Fmt.bytes(disk.info.total))")
                        .font(.caption.weight(.medium)).foregroundStyle(.primary)
                    Link("© \(kAuthor) · www.vizim.pl", destination: kAuthorURL)
                        .font(.caption2).foregroundStyle(.secondary)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                // nieprzezroczyste tło – lista przewijana pod spodem nie nachodzi na tekst
                .background(.regularMaterial, in: .rect(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.separator.opacity(0.6), lineWidth: 0.5))
                .padding(.horizontal, 10).padding(.bottom, 10).padding(.top, 6)
            }
        } detail: {
            Group {
            switch pane ?? .overview {
            case .overview: OverviewView(pane: $pane)
            case .cleanup: CleanupView(vm: cleanup)
            case .privacy: PrivacyView(vm: extras.privacy)
            case .resolve: ResolveView(vm: extras.resolve)
            case .photos: SimilarPhotosView(vm: extras.photos)
            case .startup: StartupView(vm: extras.startup)
            case .updates: UpdatesView(vm: extras.updates)
            case .extensions: ExtensionsView(vm: extras.extensions)
            case .maintenance: MaintenanceView(vm: extras.maintenance)
            case .large: LargeFilesView()
            case .uninstall: UninstallerView()
            case .duplicates: DuplicatesView()
            case .space: SpaceMapView()
            case .hidden: HiddenFilesView(vm: extras.hidden)
            case .downloads: DownloadsView(vm: extras.downloads)
            case .cloud: CloudView(vm: extras.cloud)
            case .rules: RulesView(vm: extras.rules)
            case .monitor: MonitorView(vm: extras.monitor)
            case .protection: ProtectionView(vm: extras.protection)
            case .permissions: PermissionsView(vm: extras.permissions)
            case .defaultApps: DefaultAppsView(vm: extras.defaultApps)
            case .settings: SettingsView()
            }
            }
            .scrollContentBackground(.hidden)
            .background { AppBackdrop().ignoresSafeArea() }
        }
        .onAppear { disk.refresh() }
        .onReceive(AppNav.shared.$pane) { p in
            if let p { pane = p; AppNav.shared.pane = nil }
        }
    }
}

// MARK: - Przegląd

struct OverviewView: View {
    @Binding var pane: Pane?
    @EnvironmentObject var disk: DiskMonitor
    @EnvironmentObject var cleanup: CleanupVM
    @EnvironmentObject var extras: Extras
    @Local private var checkStarted = false
    @Local private var topApps: [ProcInfo] = []
    @Local private var battery: BatteryInfo?
    private let tick = Timer.publish(every: 5, on: .main, in: .common).autoconnect()
    @Local private var snapshots: [String] = []
    @Local private var snapMsg: String?
    @Local private var purgeBusy = false
    @Local private var purgeMsg: String?
    @Local private var totalFreed = Prefs.totalFreed

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack {
                    Text("Twój Mac").font(.largeTitle.bold())
                    Spacer()
                    Button { runFullCheck() } label: { Label("Pełna kontrola", systemImage: "checkmark.seal") }
                        .controlSize(.large)
                        .help("Skanuje śmieci, prywatność, aktualizacje i elementy startowe naraz – niczego nie usuwa")
                }

                if let u = disk.appUpdate {
                    HStack(spacing: 12) {
                        Image(systemName: "arrow.down.app.fill").font(.title2).foregroundStyle(.blue)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Dostępna nowa wersja: \(kAppName) \(u.version)").font(.headline)
                            Text("Masz wersję \(SelfUpdate.current). Pobierz nową z GitHuba i zastąp nią aplikację w folderze Aplikacje.")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Pobierz") { NSWorkspace.shared.open(u.url) }.buttonStyle(.glassProminent)
                    }
                    .padding(14)
                    .glassEffect(.regular.tint(.blue.opacity(0.18)), in: .rect(cornerRadius: 16, style: .continuous))
                }

                Card {
                    HStack(alignment: .center, spacing: 28) {
                        Ring(fraction: disk.info.total > 0 ? Double(disk.info.used) / Double(disk.info.total) : 0)
                            .frame(width: 140, height: 140)
                        VStack(alignment: .leading, spacing: 10) {
                            Stat(label: String(localized: "Pojemność"), value: Fmt.bytes(disk.info.total), color: .secondary)
                            Stat(label: String(localized: "Zajęte"), value: Fmt.bytes(disk.info.used), color: .blue)
                            Stat(label: String(localized: "Wolne (z miejscem do odzyskania przez system)"), value: Fmt.bytes(disk.info.freeWithPurgeable), color: .green)
                            if disk.info.total > 0 {
                                HStack(alignment: .bottom, spacing: 10) {
                                    Stat(label: String(localized: "W tym miejsce „purgeable” (macOS zwalnia je dopiero, gdy brakuje miejsca)"), value: Fmt.bytes(disk.info.purgeable), color: .teal)
                                    Button {
                                        purgeBusy = true
                                        Task.detached(priority: .userInitiated) {
                                            let r = Purgeable.reclaim()
                                            await MainActor.run { purgeBusy = false; purgeMsg = r.log; disk.refresh() }
                                        }
                                    } label: {
                                        if purgeBusy { ProgressView().controlSize(.small) } else { Text("Odzyskaj teraz") }
                                    }
                                    .disabled(purgeBusy || disk.info.purgeable < 200_000_000)
                                    .help("Wymusza zwolnienie tego miejsca przez macOS (kilka sekund, zostaje min. 3 GB wolnego)")
                                }
                                if let m = purgeMsg { Text(m).font(.caption).foregroundStyle(.secondary) }
                            }
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 10) {
                            Button {
                                pane = .cleanup
                                cleanup.scan(.clean)
                            } label: {
                                Label("Skanuj i wyczyść", systemImage: "sparkles").frame(minWidth: 170)
                            }
                            .buttonStyle(.glassProminent).controlSize(.large)
                            .disabled(cleanup.scanning || cleanup.cleaning)
                            Button {
                                pane = .cleanup
                                cleanup.scan(.report)
                            } label: {
                                Label("Tylko skanuj", systemImage: "magnifyingglass").frame(minWidth: 170)
                            }
                            .controlSize(.large)
                            .disabled(cleanup.scanning || cleanup.cleaning)
                            if cleanup.hasScanned {
                                Text("Ostatni skan: \(Fmt.bytes(cleanup.totalFound)) do odzyskania").font(.caption).foregroundStyle(.secondary)
                            }
                            Text("Łącznie zwolniono: \(Fmt.bytes(totalFreed))").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }

                if !FS.hasFullDiskAccess { FDABanner().padding(.horizontal, -20) }

                if checkStarted {
                    Text("Wynik kontroli").font(.title2.bold())
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 12)], spacing: 12) {
                        ScanCheckCard(vm: cleanup, title: String(localized: "Śmieci systemowe"), icon: "sparkles", pane: .cleanup) { pane = $0 }
                        ScanCheckCard(vm: extras.privacy, title: String(localized: "Prywatność"), icon: "hand.raised.fill", pane: .privacy) { pane = $0 }
                        if Resolve.installedAtLaunch {
                            ScanCheckCard(vm: extras.resolve, title: String(localized: "DaVinci Resolve"), icon: "film.stack", pane: .resolve) { pane = $0 }
                        }
                        UpdatesCheckCard(vm: extras.updates) { pane = $0 }
                        StartupCheckCard(vm: extras.startup) { pane = $0 }
                    }
                }

                Card {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("Obciążenie").font(.headline)
                            Spacer()
                            Text("RAM \(Int(Double(disk.memUsed) / Double(max(disk.memTotal, 1)) * 100))% · CPU \(Int(disk.cpu * 100))% · ↓ \(Fmt.bytes(Int64(disk.netDown)))/s ↑ \(Fmt.bytes(Int64(disk.netUp)))/s")
                                .font(.callout).monospacedDigit().foregroundStyle(.secondary)
                        }
                        ForEach(topApps) { p in
                            HStack(spacing: 10) {
                                if let u = p.bundleURL { Image(nsImage: Icons.of(u.path)).resizable().frame(width: 20, height: 20) }
                                Text(p.name).lineLimit(1)
                                Spacer()
                                Text(Fmt.bytes(Int64(p.memory))).monospacedDigit().foregroundStyle(.secondary)
                                Button("Zakończ") { p.app.terminate() }.controlSize(.small)
                                    .disabled(p.app.bundleIdentifier == Bundle.main.bundleIdentifier)
                            }
                        }
                        SensorStrip(s: disk.sensors)
                        HStack {
                            Button("Zwolnij pamięć RAM") { disk.freeRAM() }.disabled(disk.busy)
                            Spacer()
                            if let b = battery {
                                Label("Bateria: kondycja \(Int(b.health * 100))% · \(b.cycles) cykli · \(b.percent)%\(b.charging ? " (ładowanie)" : "")",
                                      systemImage: b.health < 0.8 ? "battery.25" : "battery.100")
                                    .font(.callout).foregroundStyle(b.health < 0.8 ? .orange : .secondary)
                            }
                        }
                    }
                }

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 16)], spacing: 16) {
                    if Resolve.installedAtLaunch {
                        Tile(pane: .resolve, text: String(localized: "Cache renderowania, stare kopie projektów, proxy i logi DaVinci Resolve.")) { pane = $0 }
                    }
                    Tile(pane: .privacy, text: String(localized: "Wyczyść historię, ciasteczka i cache przeglądarek.")) { pane = $0 }
                    Tile(pane: .updates, text: String(localized: "Sprawdź, które aplikacje mają nowsze wersje.")) { pane = $0 }
                    Tile(pane: .maintenance, text: String(localized: "DNS, Spotlight, Launch Services, cache ikon i czcionek.")) { pane = $0 }
                    Tile(pane: .extensions, text: String(localized: "Wtyczki Quick Look, audio, OFX i rozszerzenia aplikacji.")) { pane = $0 }
                    Tile(pane: .startup, text: String(localized: "Wyłącz zbędne programy uruchamiane przy starcie.")) { pane = $0 }
                    Tile(pane: .photos, text: String(localized: "Znajdź serie i prawie identyczne zdjęcia.")) { pane = $0 }
                    Tile(pane: .large, text: String(localized: "Znajdź największe pliki i te, których nie otwierasz od miesięcy.")) { pane = $0 }
                    Tile(pane: .uninstall, text: String(localized: "Usuń aplikacje razem z resztkami w Bibliotece.")) { pane = $0 }
                    Tile(pane: .duplicates, text: String(localized: "Wyszukaj identyczne kopie plików i zdjęć.")) { pane = $0 }
                    Tile(pane: .space, text: String(localized: "Zobacz, które foldery zajmują najwięcej miejsca.")) { pane = $0 }
                }

                Card {
                    HStack(spacing: 14) {
                        IconTile(symbol: "clock.arrow.circlepath", tint: .gray)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Lokalne migawki Time Machine").font(.headline)
                            Text(snapshots.isEmpty
                                 ? "Brak lokalnych migawek."
                                 : "\(snapshots.count) migawek. macOS usuwa je sam, gdy brakuje miejsca, ale możesz to zrobić od razu (wymaga hasła).")
                                .font(.callout).foregroundStyle(.secondary)
                            if let m = snapMsg { Text(m).font(.caption).foregroundStyle(.secondary) }
                        }
                        Spacer()
                        Button("Usuń migawki") {
                            snapMsg = Disk.deleteLocalSnapshots() ? String(localized: "Migawki usunięte.") : String(localized: "Anulowano lub błąd.")
                            snapshots = Disk.localSnapshots()
                            disk.refresh()
                        }
                        .disabled(snapshots.isEmpty)
                    }
                }
            }
            .padding(24)
        }
        .onReceive(tick) { _ in refreshLoad() }
        .onAppear {
            disk.refresh()
            refreshLoad()
            totalFreed = Prefs.totalFreed
            DispatchQueue.global().async {
                let s = Disk.localSnapshots()
                DispatchQueue.main.async { snapshots = s }
            }
        }
    }

    func refreshLoad() {
        let current = battery
        DispatchQueue.global(qos: .utility).async {
            let t = Health.topApps()
            let b = current ?? Health.batteryCached()
            DispatchQueue.main.async { topApps = t; battery = b }
        }
    }

    func runFullCheck() {
        checkStarted = true
        cleanup.scan(.report)
        extras.privacy.scan(.report)
        if Resolve.installedAtLaunch { extras.resolve.scan(.report) }
        extras.updates.check()
        extras.startup.load()
    }

    struct Tile: View {
        let pane: Pane
        let text: String
        let go: (Pane) -> Void
        var body: some View {
            Button { go(pane) } label: {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: pane.icon).font(.title2).foregroundStyle(.tint).frame(width: 30)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(pane.title).font(.headline)
                        Text(text).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                    }
                    Spacer(minLength: 0)
                }
                .padding(16)
                .frame(maxWidth: .infinity, minHeight: 90, alignment: .topLeading)
                .contentShape(Rectangle())
                .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 20, style: .continuous))
            }
            .buttonStyle(.plain)
        }
    }
}

// MARK: - Ustawienia

struct SettingsView: View {
    @AppStorage("autoEnabled") private var autoEnabled = false
    @AppStorage("autoWeekly") private var autoWeekly = true
    @AppStorage("autoAgeDays") private var autoAgeDays = 7
    @AppStorage("autoDev") private var autoDev = true
    @AppStorage("autoXcode") private var autoXcode = true
    @AppStorage("autoResolve") private var autoResolve = false
    @AppStorage("lowSpaceGB") private var lowSpaceGB = 20
    @AppStorage("showMenuBar") private var showMenuBar = true
    @AppStorage(TrashWatcher.enabledKey) private var smartDelete = true
    @AppStorage(Assistant.enabledKey) private var assistant = true
    @AppStorage(SelfUpdate.enabledKey) private var selfUpdate = true
    @Local private var status: String?
    @Local private var ignored = IgnoreList.paths
    @Local private var running = false
    @EnvironmentObject var disk: DiskMonitor

    var body: some View {
        Form {
            Section {
                Toggle("Sprzątaj automatycznie w tle", isOn: $autoEnabled)
                Picker("Częstotliwość", selection: $autoWeekly) {
                    Text("Codziennie (12:00)").tag(false)
                    Text("Co tydzień (poniedziałek 12:00)").tag(true)
                }
                .disabled(!autoEnabled)
                Stepper("Usuwaj pliki cache i logi starsze niż \(autoAgeDays) dni", value: $autoAgeDays, in: 1...90)
                Toggle("Także cache narzędzi programisty (Homebrew, npm, pip…)", isOn: $autoDev)
                Toggle("Także stare DerivedData z Xcode", isOn: $autoXcode)
                if Resolve.installed {
                    Toggle("Także stary cache renderowania DaVinci Resolve (tylko gdy Resolve jest zamknięty)", isOn: $autoResolve)
                }
                Stepper("Powiadom, gdy wolnego miejsca jest mniej niż \(lowSpaceGB) GB", value: $lowSpaceGB, in: 5...500, step: 5)
                HStack {
                    Button(running ? String(localized: "Sprzątanie…") : String(localized: "Uruchom teraz")) {
                        running = true
                        let age = autoAgeDays, dev = autoDev, xc = autoXcode, rv = autoResolve
                        DispatchQueue.global(qos: .utility).async {
                            let f = AutoClean.run(ageDays: age, includeDev: dev, includeXcode: xc, includeResolve: rv)
                            DispatchQueue.main.async {
                                Prefs.totalFreed += f
                                status = String(localized: "Zwolniono \(Fmt.bytes(f)).")
                                running = false
                                disk.refresh()
                            }
                        }
                    }
                    .disabled(running)
                    if let s = status { Text(s).foregroundStyle(.secondary) }
                }
            } header: {
                Text("Automatyczne dbanie o miejsce")
            } footer: {
                Text("Działa nawet przy zamkniętej aplikacji (zadanie launchd). Usuwa tylko pliki tymczasowe, nigdy Twoje dokumenty. Aplikację trzymaj w folderze Aplikacje – zadanie wskazuje na jej lokalizację.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                if ignored.isEmpty {
                    Text("Brak. W wynikach skanu kliknij pozycję prawym przyciskiem → „Zawsze pomijaj”.").foregroundStyle(.secondary)
                }
                ForEach(ignored, id: \.self) { p in
                    HStack {
                        Text(p.replacingOccurrences(of: FS.home.path, with: "~")).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button("Usuń z listy") { IgnoreList.remove(p); ignored = IgnoreList.paths }.controlSize(.small)
                    }
                }
            } header: {
                Text("Zawsze pomijane")
            }

            Section("Pasek menu") {
                Toggle("Pokazuj wolne miejsce w pasku menu", isOn: $showMenuBar)
                Toggle("Po wyrzuceniu aplikacji do Kosza proponuj usunięcie jej resztek", isOn: $smartDelete)
                    .onChange(of: smartDelete) { _, on in if on { TrashWatcher.shared.start() } else { TrashWatcher.shared.stop() } }
                Text("Działa, gdy Czysty Dysk jest uruchomiony (np. w pasku menu) i ma Pełny dostęp do dysku.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Bezpieczeństwo") {
                Label("Pliki z Biurka, Dokumentów, Pobranych, Obrazków, Muzyki, iCloud Drive i bibliotek Zdjęć nigdy nie są kasowane trwale przez sprzątanie – co najwyżej trafiają do Kosza.", systemImage: "lock.shield.fill")
                    .font(.callout)
                Label("Pozycje, które mogą być ważne (świeżo wyrzucone do Kosza, edytowane załączniki, kopie iPhone'a, instalatory, dane aplikacji), są odznaczone i wymagają osobnego potwierdzenia.", systemImage: "exclamationmark.shield.fill")
                    .font(.callout)
                HStack {
                    Text("Każde usunięcie jest zapisywane w historii.").foregroundStyle(.secondary)
                    Spacer()
                    Button("Pokaż historię usunięć") {
                        if !FS.exists(DeleteLog.url) { try? "".write(to: DeleteLog.url, atomically: true, encoding: .utf8) }
                        NSWorkspace.shared.open(DeleteLog.url)
                    }
                }
            }

            Section("Uprawnienia") {
                HStack {
                    Label(FS.hasFullDiskAccess ? String(localized: "Pełny dostęp do dysku: nadany") : String(localized: "Pełny dostęp do dysku: brak"),
                          systemImage: FS.hasFullDiskAccess ? "checkmark.shield.fill" : "exclamationmark.shield")
                        .foregroundStyle(FS.hasFullDiskAccess ? .green : .orange)
                    Spacer()
                    Button("Otwórz ustawienia prywatności") { FS.openFullDiskAccessSettings() }
                }
                Text("Bez tego uprawnienia aplikacja nie widzi Kosza, cache Safari/Poczty ani kopii iPhone'a.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    let ok = Languages.canModifyApps
                    Label(ok ? String(localized: "Zarządzanie aplikacjami: nadane") : String(localized: "Zarządzanie aplikacjami: brak"),
                          systemImage: ok ? "checkmark.shield.fill" : "exclamationmark.shield")
                        .foregroundStyle(ok ? .green : .orange)
                    Spacer()
                    Button("Otwórz ustawienia") { NSWorkspace.shared.open(Languages.appManagementURL) }
                }
                Text("Potrzebne do usuwania nieużywanych języków z aplikacji (macOS chroni pakiety aplikacji przed zmianami).")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Asystent i aktualizacje") {
                Toggle("Asystent: powiadomienia o dużym Koszu, aplikacjach zużywających dużo pamięci, nieużywanych aplikacjach i adware", isOn: $assistant)
                Toggle("Sprawdzaj codziennie, czy jest nowa wersja \(kAppName) (GitHub)", isOn: $selfUpdate)
                HStack {
                    Button(disk.updateChecking ? String(localized: "Sprawdzanie…") : String(localized: "Sprawdź teraz")) { disk.checkSelfUpdate(force: true) }
                        .disabled(disk.updateChecking)
                    if let u = disk.appUpdate {
                        Text("Dostępna wersja \(u.version)").foregroundStyle(.blue)
                        Button("Pobierz") { NSWorkspace.shared.open(u.url) }
                    } else if let d = disk.updateChecked {
                        Text("Masz najnowszą wersję · sprawdzono \(Fmt.date(d))").foregroundStyle(.secondary)
                    }
                }
            }

            Section("O programie") {
                HStack(spacing: 14) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 48, height: 48)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("\(kAppName) \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")").font(.headline)
                        Text("Autor: \(kAuthor)").foregroundStyle(.secondary)
                        Link("www.vizim.pl", destination: kAuthorURL)
                    }
                }
            }

            Section("Bezpieczeństwo") {
                Text("• Pamięć podręczna, logi i Kosz – usuwane trwale (odtwarzają się same).\n• Twoje pliki, aplikacje, instalatory i kopie urządzeń – zawsze do Kosza.\n• Foldery systemowe i główne foldery użytkownika są chronione przed usunięciem.\n• Log automatycznego sprzątania: ~/Library/Logs/CzystyDysk.log")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Ustawienia")
        .onChange(of: autoEnabled) { _, _ in syncAgent() }
        .onChange(of: autoWeekly) { _, _ in syncAgent() }
    }

    func syncAgent() {
        if autoEnabled {
            status = Agent.install(weekly: autoWeekly) ? String(localized: "Zadanie w tle zainstalowane.") : String(localized: "Nie udało się zainstalować zadania.")
        } else {
            Agent.uninstall()
            status = String(localized: "Automatyczne sprzątanie wyłączone.")
        }
    }
}

// MARK: - Pasek menu

struct MenuContent: View {
    @EnvironmentObject var disk: DiskMonitor
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text("Dysk: wolne \(Fmt.bytes(disk.info.freeWithPurgeable)) z \(Fmt.bytes(disk.info.total))")
        Text("RAM: \(Fmt.bytes(Int64(disk.memUsed))) z \(Fmt.bytes(Int64(disk.memTotal))) (\(Int(Double(disk.memUsed) / Double(max(disk.memTotal, 1)) * 100))%)")
        Text("CPU: \(Int(disk.cpu * 100))%")
        Text("Sieć: ↓ \(Fmt.bytes(Int64(disk.netDown)))/s  ↑ \(Fmt.bytes(Int64(disk.netUp)))/s")
        if let t = disk.sensors.cpu {
            Text("Temperatura procesora: \(Int(t.rounded())) °C (maks. \(Int((disk.sensors.cpuMax ?? t).rounded())) °C)")
        }
        if let t = disk.sensors.ssd { Text("Temperatura dysku SSD: \(Int(t.rounded())) °C") }
        if let t = disk.sensors.battery { Text("Temperatura baterii: \(Int(t.rounded())) °C") }
        ForEach(Array(disk.sensors.fans.enumerated()), id: \.offset) { i, rpm in
            if disk.sensors.fans.count > 1 { Text("Wentylator \(i + 1): \(rpm) obr./min") } else { Text("Wentylator: \(rpm) obr./min") }
        }
        Divider()
        Button("Otwórz \(kAppName)") {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
        Button(disk.busy ? String(localized: "Sprzątanie…") : String(localized: "Szybkie sprzątanie (cache i logi starsze niż 3 dni)")) { disk.quickClean() }
            .disabled(disk.busy)
        Button("Zwolnij pamięć RAM (wymaga hasła)") { disk.freeRAM() }.disabled(disk.busy)
        Button("Opróżnij Kosz") {
            Shell.appleScript("tell application \"Finder\" to empty trash")
            disk.refresh()
        }
        Divider()
        if let u = disk.appUpdate {
            Button("Nowa wersja \(u.version) – pobierz…") { NSWorkspace.shared.open(u.url) }
        }
        Button("O programie (\(kAuthor))") { showAbout() }
        Button("Zakończ") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }
}

// MARK: - Wspólne komponenty

/// Temperatury i wentylatory w karcie „Obciążenie”.
struct SensorStrip: View {
    let s: SensorReading

    private func color(_ t: Double, hot: Double) -> Color { t >= hot ? .red : t >= hot - 15 ? .orange : .secondary }

    var body: some View {
        if s.cpu != nil || !s.fans.isEmpty {
            HStack(spacing: 18) {
                if let t = s.cpu {
                    Label("Procesor \(Int(t.rounded())) °C", systemImage: "cpu")
                        .foregroundStyle(color(s.cpuMax ?? t, hot: 95))
                        .help(String(localized: "Średnia z czujników rdzeni; najgorętszy: \(Int((s.cpuMax ?? t).rounded())) °C"))
                }
                if let t = s.ssd { Label("SSD \(Int(t.rounded())) °C", systemImage: "internaldrive").foregroundStyle(color(t, hot: 70)) }
                if let t = s.battery { Label("Bateria \(Int(t.rounded())) °C", systemImage: "battery.75").foregroundStyle(color(t, hot: 45)) }
                ForEach(Array(s.fans.enumerated()), id: \.offset) { i, rpm in
                    let mx = i < s.fansMax.count ? s.fansMax[i] : 0
                    Label(mx > 0 ? "\(rpm) / \(mx) obr./min" : "\(rpm) obr./min", systemImage: "fan")
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .font(.callout).monospacedDigit()
        }
    }
}

struct PaneHeader<Trailing: View>: View {
    let title: String
    let subtitle: String
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 30, weight: .bold, design: .rounded))
                Text(subtitle).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            trailing()
        }
        .padding(.horizontal, 24).padding(.top, 20).padding(.bottom, 14)
    }
}

struct EmptyState: View {
    let icon: String
    let title: String
    let text: String
    let action: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 46, weight: .medium))
                .foregroundStyle(.linearGradient(colors: [.mint, .teal, .blue], startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: 104, height: 104)
                .glassEffect(.regular, in: .circle)
            Text(title).font(.title2.bold())
            Text(text).foregroundStyle(.secondary)
            Button("Skanuj teraz", action: action).buttonStyle(.glassProminent).controlSize(.large).padding(.top, 6)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct IconTile: View {
    let symbol: String
    let tint: Color
    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 34, height: 34)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(tint.gradient))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.white.opacity(0.35), lineWidth: 0.5))
            .shadow(color: tint.opacity(0.35), radius: 6, y: 3)
    }
}

struct Card<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View {
        content()
            .padding(22)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassEffect(.regular, in: .rect(cornerRadius: 24, style: .continuous))
    }
}

struct Stat: View {
    let label: String
    let value: String
    let color: Color
    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(color).frame(width: 9, height: 9)
            Text(label).foregroundStyle(.secondary)
            Spacer(minLength: 12)
            Text(value).font(.headline).monospacedDigit()
        }
        .frame(maxWidth: 440)
    }
}

struct Ring: View {
    let fraction: Double
    var body: some View {
        ZStack {
            Circle().stroke(Color.primary.opacity(0.08), lineWidth: 18)
            Circle().trim(from: 0, to: fraction)
                .stroke(AngularGradient(colors: fraction > 0.9 ? [.orange, .red, .orange] : [.mint, .teal, .blue, .indigo, .mint], center: .center),
                        style: StrokeStyle(lineWidth: 18, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .shadow(color: (fraction > 0.9 ? Color.red : Color.teal).opacity(0.45), radius: 10)
                .animation(.smooth(duration: 0.8), value: fraction)
            VStack(spacing: 0) {
                Text("\(Int((fraction * 100).rounded()))%").font(.system(size: 32, weight: .bold, design: .rounded)).monospacedDigit()
                    .contentTransition(.numericText())
                Text("zajęte").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct UsageBar: View {
    let info: DiskInfo
    var body: some View {
        GeometryReader { g in
            let total = Double(max(info.total, 1))
            HStack(spacing: 0) {
                Rectangle().fill(LinearGradient(colors: [.indigo, .blue], startPoint: .leading, endPoint: .trailing))
                    .frame(width: g.size.width * Double(info.used) / total)
                Rectangle().fill(Color.teal.opacity(0.7)).frame(width: g.size.width * Double(info.purgeable) / total)
                Rectangle().fill(Color.primary.opacity(0.1))
            }
            .clipShape(Capsule())
        }
    }
}

struct FDABanner: View {
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "lock.shield").font(.title2).foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("Nadaj Pełny dostęp do dysku").font(.headline)
                Text("Ustawienia systemowe → Prywatność i ochrona → Pełny dostęp do dysku → dodaj „Czysty Dysk”, potem uruchom go ponownie. Bez tego część miejsc (Kosz, Poczta, Safari, kopie iPhone'a) jest niewidoczna.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Otwórz ustawienia") { FS.openFullDiskAccessSettings() }
        }
        .padding(14)
        .glassEffect(.regular.tint(.orange.opacity(0.2)), in: .rect(cornerRadius: 16, style: .continuous))
        .padding(.horizontal, 16).padding(.top, 4)
        .padding(.horizontal, 20).padding(.bottom, 10)
    }
}

struct FolderPicker: View {
    @Binding var url: URL

    static func choose() -> URL? {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.allowsMultipleSelection = false
        p.prompt = String(localized: "Wybierz")
        return p.runModal() == .OK ? p.url : nil
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(nsImage: Icons.of(url.path)).resizable().frame(width: 18, height: 18)
            Text(url.path == FS.home.path ? String(localized: "Katalog domowy") : url.lastPathComponent).lineLimit(1)
            Button("Zmień…") { if let u = Self.choose() { url = u } }
        }
    }
}

/// Command Line Tools nie zawierają wtyczki SwiftUIMacros, więc `@State` (makro) nie działa bez Xcode.
/// Alias do struktury property wrappera omija makro.
typealias Local<Value> = SwiftUI.State<Value>


// MARK: - Karty „Pełnej kontroli”

struct CheckCard: View {
    let title: String
    let icon: String
    let value: String
    let detail: String
    let busy: Bool
    let warn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image(systemName: icon).foregroundStyle(.tint)
                    Text(title).font(.headline)
                    Spacer()
                    if busy { ProgressView().controlSize(.small) }
                    else { Image(systemName: warn ? "exclamationmark.circle.fill" : "checkmark.circle.fill").foregroundStyle(warn ? .orange : .green) }
                }
                Text(busy ? String(localized: "Sprawdzanie…") : value).font(.title3.bold()).monospacedDigit()
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            .padding(16)
            .frame(maxWidth: .infinity, minHeight: 104, alignment: .topLeading)
            .contentShape(Rectangle())
            .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 20, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

struct ScanCheckCard: View {
    @ObservedObject var vm: CleanupVM
    let title: String
    let icon: String
    let pane: Pane
    let go: (Pane) -> Void
    var body: some View {
        let count = vm.results.reduce(0) { $0 + $1.items.count }
        CheckCard(title: title, icon: icon, value: Fmt.bytes(vm.totalFound),
                  detail: count == 0 ? String(localized: "Nic do wyczyszczenia") : String(localized: "\(count) pozycji do przejrzenia"),
                  busy: vm.scanning, warn: vm.totalFound > 500_000_000) { go(pane) }
    }
}

struct UpdatesCheckCard: View {
    @ObservedObject var vm: UpdatesVM
    let go: (Pane) -> Void
    var body: some View {
        CheckCard(title: String(localized: "Aktualizacje"), icon: "arrow.down.circle",
                  value: vm.updates.isEmpty ? String(localized: "Aktualne") : String(localized: "\(vm.updates.count) do aktualizacji"),
                  detail: vm.updates.prefix(3).map(\.name).joined(separator: ", "),
                  busy: vm.checking, warn: !vm.updates.isEmpty) { go(.updates) }
    }
}

struct StartupCheckCard: View {
    @ObservedObject var vm: StartupVM
    let go: (Pane) -> Void
    var body: some View {
        let own = vm.items.filter { !$0.isApple }
        let bad = own.filter { $0.broken || $0.signed == false }.count
        CheckCard(title: String(localized: "Elementy startowe"), icon: "power", value: String(localized: "\(own.count) elementów"),
                  detail: bad > 0 ? String(localized: "\(bad) uszkodzonych lub niepodpisanych – sprawdź") : String(localized: "Bez uszkodzonych i niepodpisanych"),
                  busy: vm.loading, warn: bad > 0) { go(.startup) }
    }
}


/// Tło okna: miękki, wielobarwny gradient, przez który prześwituje szkło kart (Liquid Glass).
struct AppBackdrop: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let dark = scheme == .dark
        ZStack {
            (dark ? Color(red: 0.06, green: 0.07, blue: 0.10) : Color(red: 0.95, green: 0.96, blue: 0.98))
            MeshGradient(width: 3, height: 3, points: [
                [0, 0], [0.5, 0], [1, 0],
                [0, 0.5], [0.55, 0.45], [1, 0.5],
                [0, 1], [0.5, 1], [1, 1],
            ], colors: dark ? [
                .indigo.opacity(0.55), .blue.opacity(0.35), .teal.opacity(0.40),
                .purple.opacity(0.25), .clear, .cyan.opacity(0.25),
                .teal.opacity(0.30), .blue.opacity(0.20), .indigo.opacity(0.45),
            ] : [
                .mint.opacity(0.35), .cyan.opacity(0.25), .blue.opacity(0.25),
                .teal.opacity(0.20), .white.opacity(0.2), .indigo.opacity(0.15),
                .blue.opacity(0.20), .mint.opacity(0.25), .purple.opacity(0.18),
            ])
            .blur(radius: 40)
        }
    }
}
