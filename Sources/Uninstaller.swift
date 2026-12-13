import SwiftUI
import AppKit

struct AppInfo: Identifiable, Hashable {
    var id: URL { url }
    let url: URL
    let name: String
    let bundleId: String
    let version: String
    var size: Int64?
    var lastUsed: Date? = nil
    var appStore = false
    var caskToken: String? = nil
    var isApple: Bool { bundleId.hasPrefix("com.apple.") }
}

enum Leftovers {
    static let userDirs = ["Application Support", "Caches", "Preferences", "Preferences/ByHost", "Containers",
                           "Group Containers", "Saved Application State", "Logs", "HTTPStorages", "WebKit", "Cookies",
                           "LaunchAgents", "Application Scripts", "Internet Plug-Ins", "Logs/DiagnosticReports"]
    static let systemDirs = ["/Library/Application Support", "/Library/Caches", "/Library/Preferences",
                             "/Library/LaunchAgents", "/Library/LaunchDaemons", "/Library/PrivilegedHelperTools",
                             "/Library/Logs", "/Library/Internet Plug-Ins"]

    static func find(for app: AppInfo, others: [String] = []) -> [CleanItem] {
        let bid = app.bundleId.lowercased()
        let longer = others.map { $0.lowercased() }.filter { $0 != bid && $0.hasPrefix(bid + ".") }
        let name = app.name.lowercased()
        let nameNoSpace = name.replacingOccurrences(of: " ", with: "")
        var urls: [URL] = userDirs.map { FS.lib($0) } + systemDirs.map { URL(fileURLWithPath: $0) }
        urls.removeAll { !FS.isDir($0) }
        var out: [CleanItem] = []
        var seen = Set<String>()
        for dir in urls {
            for c in FS.children(dir) {
                let n = c.lastPathComponent.lowercased()
                var hit = false
                if !bid.isEmpty && bid.split(separator: ".").count >= 2 {
                    let b = (n as NSString).deletingPathExtension
                    // „com.firma.app” to pełna nazwa (deletingPathExtension uciąłby „.app”), „com.firma.app.plist” – z rozszerzeniem
                    if n == bid || b == bid || n.hasPrefix(bid + ".") || n.hasPrefix(bid + "_") || n.hasSuffix("." + bid)
                        || n.contains("." + bid + ".") { hit = true }
                    if longer.contains(where: { n.hasPrefix($0) || n.contains("." + $0) }) { hit = false; continue }
                }
                if name.count >= 4 {
                    let base = (n as NSString).deletingPathExtension
                    if base == name || base == nameNoSpace || n.hasPrefix(name + "_") || n.hasPrefix(nameNoSpace + "_") { hit = true }
                }
                guard hit, !FS.isProtected(c), seen.insert(c.path).inserted else { continue }
                var item = CleanItem(url: c, name: c.lastPathComponent, size: FS.size(of: c), selected: true, mode: .trash,
                                     note: c.deletingLastPathComponent().path.replacingOccurrences(of: FS.home.path, with: "~"))
                item.risk = Leftovers.dataRisk(c)
                out.append(item)
            }
        }
        return out.sorted { $0.size > $1.size }
    }

    /// Foldery z danymi aplikacji (nie cache) – mogą zawierać projekty, bazy, dokumenty.
    static func dataRisk(_ u: URL) -> String? {
        let p = u.path
        let dataDirs = ["/Library/Application Support/", "/Library/Containers/", "/Library/Group Containers/"]
        guard dataDirs.contains(where: { p.contains($0) }), FS.isDir(u) else { return nil }
        return String(localized: "Dane aplikacji – mogą zawierać Twoje projekty, dokumenty lub bazy. Trafią do Kosza.")
    }

    /// Czy aplikacja o danym identyfikatorze jest gdzieś zainstalowana (także na innym dysku).
    static func installedAnywhere(_ id: String) -> Bool {
        if !NSWorkspace.shared.urlsForApplications(withBundleIdentifier: id).isEmpty { return true }
        let r = Shell.run("/usr/bin/mdfind", ["kMDItemCFBundleIdentifier == '\(id.replacingOccurrences(of: "'", with: ""))'"], timeout: 10)
        return r.out.split(separator: "\n").contains { $0.hasSuffix(".app") }
    }

    /// Resztki po aplikacjach, których już nie ma (konserwatywnie – nic nie jest domyślnie zaznaczone).
    static func orphans(installed: [AppInfo]) -> [CleanItem] {
        let ids = Set(installed.map { $0.bundleId.lowercased() }).filter { !$0.isEmpty }
        let vendors = Set(ids.map { $0.split(separator: ".").prefix(2).joined(separator: ".") })
        let dirs = ["Application Support", "Caches", "Containers", "Preferences", "Saved Application State", "HTTPStorages", "WebKit"]
        var out: [CleanItem] = []
        for d in dirs {
            for c in FS.children(FS.lib(d)) {
                var n = c.lastPathComponent
                for ext in [".plist", ".savedState", ".binarycookies"] where n.hasSuffix(ext) { n = String(n.dropLast(ext.count)) }
                let lower = n.lowercased()
                let parts = lower.split(separator: ".")
                guard parts.count >= 3, lower.range(of: #"^[a-z0-9-]+(\.[a-z0-9_-]+){2,}$"#, options: .regularExpression) != nil else { continue }
                if lower.hasPrefix("com.apple.") || lower.hasPrefix("group.") || lower.hasPrefix("pl.czystydysk") || lower.hasPrefix("pl.vizim.czystydysk") { continue }
                let vendor = parts.prefix(2).joined(separator: ".")
                if vendors.contains(vendor) { continue }
                if ids.contains(where: { lower.hasPrefix($0) || $0.hasPrefix(lower) }) { continue }
                if !NSRunningApplication.runningApplications(withBundleIdentifier: n).isEmpty { continue }
                if installedAnywhere(n) { continue }
                let s = FS.size(of: c)
                var item = CleanItem(url: c, name: n, size: s, selected: false, mode: .trash, note: "~/Library/" + d)
                // używane niedawno → aplikacja może być na odłączonym dysku albo uruchamiana inaczej
                if let m = FS.modDate(c), Date().timeIntervalSince(m) < 90 * 86_400 {
                    item.risk = String(localized: "Zmieniane \(Fmt.date(m)) – aplikacja może być zainstalowana na odłączonym dysku.")
                } else {
                    item.risk = dataRisk(c)
                }
                out.append(item)
            }
        }
        return out.sorted { $0.size > $1.size }
    }
}

@MainActor
final class UninstallerVM: ObservableObject {
    enum Tab: String, CaseIterable {
        case apps = "Aplikacje", orphans = "Resztki po usuniętych"
        var title: String { self == .apps ? String(localized: "Aplikacje") : String(localized: "Resztki po usuniętych") }
    }
    @Published var tab: Tab = .apps
    @Published var apps: [AppInfo] = []
    @Published var loading = false
    @Published var search = ""
    @Published var selected: AppInfo.ID?
    @Published var leftovers: [CleanItem] = []
    @Published var includeApp = true
    @Published var finding = false
    @Published var orphans: [CleanItem] = []
    @Published var scanningOrphans = false
    @Published var orphansScanned = false
    @Published var message: String?

    var selectedApp: AppInfo? { apps.first { $0.id == selected } }
    enum Sort: String, CaseIterable {
        case name = "Nazwa", size = "Rozmiar", lastUsed = "Ostatnio używane"
        var title: String {
            switch self {
            case .name: String(localized: "Nazwa")
            case .size: String(localized: "Rozmiar")
            case .lastUsed: String(localized: "Ostatnio używane")
            }
        }
    }
    @Published var sort: Sort = .name

    var filtered: [AppInfo] {
        let base = search.isEmpty ? apps : apps.filter { $0.name.localizedCaseInsensitiveContains(search) || $0.bundleId.localizedCaseInsensitiveContains(search) }
        switch sort {
        case .name: return base
        case .size: return base.sorted { ($0.size ?? 0) > ($1.size ?? 0) }
        case .lastUsed: return base.sorted { ($0.lastUsed ?? .distantPast) < ($1.lastUsed ?? .distantPast) }
        }
    }

    func load() {
        guard !loading else { return }
        loading = true
        Task.detached(priority: .userInitiated) {
            var list: [AppInfo] = []
            for root in [URL(fileURLWithPath: "/Applications"), FS.h("Applications")] {
                for c in FS.children(root) {
                    if c.pathExtension == "app" { if let a = Self.info(c) { list.append(a) } }
                    else if FS.isDir(c) && !FS.isSymlink(c) {
                        for cc in FS.children(c) where cc.pathExtension == "app" { if let a = Self.info(cc) { list.append(a) } }
                    }
                }
            }
            list.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            let casks = Homebrew.brew != nil ? Homebrew.caskApps() : [:]
            for i in list.indices { list[i].caskToken = casks[list[i].url.lastPathComponent] }
            let snapshot = list
            await MainActor.run { self.apps = snapshot; self.loading = false }
            // rozmiary liczymy w tle, równolegle (4 naraz), aktualizując listę paczkami
            await withTaskGroup(of: (URL, Int64).self) { g in
                var it = snapshot.makeIterator()
                var running = 0
                while running < 4, let a = it.next() { g.addTask { (a.url, FS.size(of: a.url)) }; running += 1 }
                var batch: [URL: Int64] = [:]
                while let (u, s) = await g.next() {
                    batch[u] = s
                    if let a = it.next() { g.addTask { (a.url, FS.size(of: a.url)) } }
                    if batch.count >= 8 {
                        let b = batch; batch = [:]
                        await MainActor.run { self.applySizes(b) }
                    }
                }
                let b = batch
                await MainActor.run { self.applySizes(b) }
            }
        }
    }

    private func applySizes(_ b: [URL: Int64]) {
        for i in apps.indices { if let s = b[apps[i].url] { apps[i].size = s } }
    }

    nonisolated static func info(_ url: URL) -> AppInfo? {
        let b = Bundle(url: url)
        let name = FS.fm.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        var lastUsed: Date?
        if let md = MDItemCreateWithURL(nil, url as CFURL) {
            lastUsed = MDItemCopyAttribute(md, kMDItemLastUsedDate) as? Date
        }
        return AppInfo(url: url, name: name, bundleId: b?.bundleIdentifier ?? "",
                       version: (b?.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "", size: nil,
                       lastUsed: lastUsed, appStore: FS.exists(url.appendingPathComponent("Contents/_MASReceipt/receipt")))
    }

    /// Aplikacja upuszczona na okno – dodaj (jeśli spoza /Applications) i wybierz.
    func dropped(_ url: URL) -> Bool {
        guard url.pathExtension == "app", let a = Self.info(url) else { return false }
        if !apps.contains(where: { $0.url == url }) {
            apps.append(a)
            Task.detached(priority: .userInitiated) {
                let s = FS.size(of: url)
                await MainActor.run { self.applySizes([url: s]) }
            }
        }
        tab = .apps
        search = ""
        select(url)
        return true
    }

    func select(_ id: AppInfo.ID?) {
        selected = id
        leftovers = []
        message = nil
        guard let app = selectedApp else { return }
        finding = true
        let others = apps.map(\.bundleId)
        Task.detached(priority: .userInitiated) {
            let l = Leftovers.find(for: app, others: others)
            await MainActor.run {
                if self.selected == app.id { self.leftovers = l; self.finding = false }
            }
        }
    }

    var removalSize: Int64 {
        (includeApp ? (selectedApp?.size ?? 0) : 0) + leftovers.filter(\.selected).reduce(0) { $0 + $1.size }
    }

    var resetItems: [CleanItem] { leftovers.filter(\.selected) }

    /// resetOnly – „Reset aplikacji”: usuwa ustawienia, cache i dane, aplikacja zostaje (i jest uruchamiana ponownie, jeśli działała).
    func uninstall(resetOnly: Bool = false) {
        guard let app = selectedApp else { return }
        let withApp = includeApp && !resetOnly
        if withApp { TrashWatcher.shared.suppress(app.bundleId) }
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleId)
        let wasRunning = !running.isEmpty
        for r in running { r.terminate() }
        Task.detached(priority: .userInitiated) {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            var targets = await MainActor.run { self.leftovers.filter(\.selected).map(\.url) }
            if withApp { targets.insert(app.url, at: 0) }
            var failed: [URL] = []
            for u in targets where FS.exists(u) {
                if (try? FS.trash(u)) == nil { failed.append(u) }
            }
            var adminOK = true
            if !failed.isEmpty { adminOK = Shell.adminRemove(failed) }
            // aplikacja z Homebrew – usuń też wpis casku (sama aplikacja jest już w Koszu)
            if let t = app.caskToken, withApp, !FS.exists(app.url) { _ = Homebrew.forgetCask(t) }
            if resetOnly && wasRunning { _ = await MainActor.run { NSWorkspace.shared.open(app.url) } }
            let fails = failed.count
            let count = targets.count
            let ok = adminOK
            await MainActor.run {
                if resetOnly && fails == 0 {
                    self.message = String(localized: "Zresetowano \(app.name) – ustawienia i dane (\(count) elementów) trafiły do Kosza.")
                } else if fails == 0 {
                    self.message = String(localized: "Usunięto \(app.name) (\(count) elementów trafiło do Kosza).")
                } else if ok {
                    self.message = String(localized: "Usunięto \(app.name). \(fails) elementów wymagało uprawnień administratora i trafiło do Kosza.")
                } else {
                    self.message = String(localized: "Nie udało się usunąć \(fails) elementów (brak uprawnień lub anulowano).")
                }
                if !FS.exists(app.url) {
                    self.apps.removeAll { $0.id == app.id }
                    self.selected = nil
                }
                self.leftovers = []
            }
        }
    }

    func scanOrphans() {
        scanningOrphans = true
        orphans = []
        let installed = apps
        Task.detached(priority: .userInitiated) {
            let o = Leftovers.orphans(installed: installed)
            await MainActor.run { self.orphans = o; self.scanningOrphans = false; self.orphansScanned = true }
        }
    }

    func removeOrphans() {
        var freed: Int64 = 0
        for o in orphans where o.selected {
            if (try? FS.trash(o.url)) != nil { freed += o.size }
        }
        orphans.removeAll { $0.selected && !FS.exists($0.url) }
        message = String(localized: "Przeniesiono do Kosza \(Fmt.bytes(freed)).")
    }
}

struct UninstallerView: View {
    @EnvironmentObject var vm: UninstallerVM
    @Local private var confirm = false
    @Local private var confirmOrphans = false
    @Local private var confirmReset = false

    var body: some View {
        VStack(spacing: 0) {
            PaneHeader(title: String(localized: "Deinstalator"), subtitle: String(localized: "Usuwa aplikacje razem z ich ustawieniami, cache i plikami pomocniczymi.")) {
                Picker("", selection: $vm.tab) {
                    ForEach(UninstallerVM.Tab.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented).frame(width: 300).labelsHidden()
            }
            if vm.tab == .apps { appsPane } else { orphansPane }
        }
        .onAppear { if vm.apps.isEmpty { vm.load() } }
    }

    var appsPane: some View {
        HSplitView {
            VStack(spacing: 0) {
                HStack(spacing: 6) {
                    TextField("Szukaj aplikacji", text: $vm.search).textFieldStyle(.roundedBorder)
                    Picker("", selection: $vm.sort) {
                        ForEach(UninstallerVM.Sort.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .labelsHidden().frame(width: 150)
                    .help("Sortuj – „Ostatnio używane” pokazuje najpierw aplikacje dawno nieużywane")
                }
                .padding(10)
                List(vm.filtered, selection: Binding(get: { vm.selected }, set: { vm.select($0) })) { app in
                    HStack(spacing: 10) {
                        Image(nsImage: Icons.of(app.url.path)).resizable().frame(width: 28, height: 28)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(app.name).lineLimit(1)
                            Text([app.isApple ? "Apple" : nil, app.appStore ? String(localized: "App Store") : nil,
                                  String(localized: "używana: ") + (app.lastUsed.map { Fmt.date($0) } ?? "nigdy/nieznane")].compactMap { $0 }.joined(separator: " · "))
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(app.size.map(Fmt.bytes) ?? "…").font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    }
                    .tag(app.id)
                }
                .overlay { if vm.loading { ProgressView() } }
                .dropDestination(for: URL.self) { urls, _ in
                    _ = urls.contains { vm.dropped($0) }
                }
                HStack {
                    Text("\(vm.apps.count) aplikacji").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button { vm.load() } label: { Image(systemName: "arrow.clockwise") }.buttonStyle(.borderless)
                }
                .padding(8)
            }
            .frame(minWidth: 260, idealWidth: 300, maxWidth: 380)

            detail.frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
                .dropDestination(for: URL.self) { urls, _ in _ = urls.contains { vm.dropped($0) } }
        }
    }

    @ViewBuilder var detail: some View {
        if let app = vm.selectedApp {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 16) {
                    Image(nsImage: Icons.of(app.url.path)).resizable().frame(width: 64, height: 64)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(app.name).font(.title2.bold())
                        Text([app.version.isEmpty ? nil : String(localized: "Wersja \(app.version)"), app.bundleId,
                              app.caskToken.map { String(localized: "Homebrew: \($0)") }].compactMap { $0 }.joined(separator: " · "))
                            .foregroundStyle(.secondary).textSelection(.enabled)
                        Text(app.url.path).font(.caption).foregroundStyle(.secondary)
                        if let d = app.lastUsed { Text("Ostatnio używana: \(Fmt.date(d))").font(.caption).foregroundStyle(.secondary) }
                    }
                    Spacer()
                }
                .padding(20)
                if app.isApple {
                    Label("To aplikacja Apple. Usuwaj tylko, jeśli na pewno jej nie potrzebujesz (można ją pobrać ponownie z App Store).",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.callout).foregroundStyle(.orange).padding(.horizontal, 20).padding(.bottom, 10)
                }
                List {
                    Section("Aplikacja") {
                        HStack {
                            Toggle("", isOn: $vm.includeApp).labelsHidden().toggleStyle(.checkbox)
                            Text(app.url.lastPathComponent)
                            Spacer()
                            Text(app.size.map(Fmt.bytes) ?? "…").monospacedDigit().foregroundStyle(.secondary)
                        }
                    }
                    Section(vm.finding ? String(localized: "Szukanie powiązanych plików…") : String(localized: "Powiązane pliki (\(vm.leftovers.count))")) {
                        ForEach($vm.leftovers) { $it in
                            HStack(spacing: 8) {
                                Toggle("", isOn: $it.selected).labelsHidden().toggleStyle(.checkbox)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(it.name).lineLimit(1).truncationMode(.middle)
                                    Text(it.note ?? "").font(.caption).foregroundStyle(.secondary)
                                    if let r = it.risk { RiskLabel(text: r) }
                                }
                                Spacer()
                                Text(Fmt.bytes(it.size)).monospacedDigit().foregroundStyle(.secondary)
                            }
                            .contextMenu { Button("Pokaż w Finderze") { FS.reveal([it.url]) } }
                        }
                        if !vm.finding && vm.leftovers.isEmpty {
                            Text("Brak – aplikacja nie zostawiła plików w Bibliotece.").foregroundStyle(.secondary)
                        }
                    }
                }
                Divider()
                HStack {
                    if let m = vm.message { Text(m).foregroundStyle(.secondary).lineLimit(2) }
                    Spacer()
                    Text("\(Text("Razem:").foregroundStyle(.secondary)) \(Text(Fmt.bytes(vm.removalSize)).bold())")
                    Button("Resetuj…") { confirmReset = true }
                        .controlSize(.large)
                        .help(String(localized: "Usuwa ustawienia, cache i dane aplikacji – jak po świeżej instalacji. Sama aplikacja zostaje."))
                        .disabled(vm.finding || vm.resetItems.isEmpty)
                    Button(vm.includeApp ? "Odinstaluj" : "Usuń zaznaczone") { confirm = true }
                        .buttonStyle(.glassProminent).tint(.red).controlSize(.large)
                        .disabled(vm.finding || (!vm.includeApp && !vm.leftovers.contains(where: \.selected)))
                }
                .padding(14)
            }
            .alert("Zresetować \(app.name)?", isPresented: $confirmReset) {
                Button("Resetuj", role: .destructive) { vm.uninstall(resetOnly: true) }
                Button("Anuluj", role: .cancel) {}
            } message: {
                Text(String(localized: "Aplikacja zostanie zamknięta, a jej ustawienia, cache i dane (\(vm.resetItems.count) elementów, \(Fmt.bytes(vm.resetItems.reduce(0) { $0 + $1.size }))) trafią do Kosza. Po resecie uruchomi się jak po świeżej instalacji – może być potrzebne ponowne logowanie lub aktywacja licencji."))
            }
            .alert("Odinstalować \(app.name)?", isPresented: $confirm) {
                Button("Odinstaluj", role: .destructive) { vm.uninstall() }
                Button("Anuluj", role: .cancel) {}
            } message: {
                let data = vm.leftovers.filter { $0.selected && $0.risk != nil }
                Text(String(localized: "Aplikacja zostanie zamknięta, a zaznaczone elementy (\(Fmt.bytes(vm.removalSize))) trafią do Kosza – można je z niego przywrócić. Pliki systemowe mogą wymagać hasła administratora.")
                     + (data.isEmpty ? "" : String(localized: "\n\nUwaga: wśród nich są dane aplikacji (\(data.prefix(4).map(\.name).joined(separator: ", "))\(data.count > 4 ? "…" : "")) – mogą zawierać Twoje projekty lub dokumenty.")))
            }
        } else {
            VStack(spacing: 8) {
                if let m = vm.message { Label(m, systemImage: "checkmark.circle.fill").foregroundStyle(.green).padding(.bottom, 10) }
                Image(systemName: "app.badge.checkmark").font(.system(size: 44)).foregroundStyle(.secondary)
                Text("Wybierz aplikację z listy").font(.title3)
                Text("Pokażę, ile miejsca zajmuje i jakie pliki zostawiła w systemie.").foregroundStyle(.secondary)
                Text("Możesz też przeciągnąć tu aplikację z Findera. Odznacz samą aplikację, by ją „zresetować” (usunąć tylko jej ustawienia i cache).")
                    .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 380)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    var orphansPane: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Ustawienia i cache aplikacji, których nie ma już na tym Macu. Sprawdź każdą pozycję – nic nie jest zaznaczone domyślnie.")
                    .foregroundStyle(.secondary)
                Spacer()
                Button { vm.scanOrphans() } label: { Label(vm.orphansScanned ? "Skanuj ponownie" : "Szukaj resztek", systemImage: "magnifyingglass") }
                    .disabled(vm.scanningOrphans || vm.loading)
            }
            .padding(.horizontal, 20).padding(.bottom, 10)
            List {
                ForEach($vm.orphans) { $it in
                    HStack(spacing: 8) {
                        Toggle("", isOn: $it.selected).labelsHidden().toggleStyle(.checkbox)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(it.name).lineLimit(1)
                            Text(it.note ?? "").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(Fmt.bytes(it.size)).monospacedDigit().foregroundStyle(.secondary)
                    }
                    .contextMenu { Button("Pokaż w Finderze") { FS.reveal([it.url]) } }
                }
            }
            .overlay {
                if vm.scanningOrphans { ProgressView("Szukanie…") }
                else if vm.orphansScanned && vm.orphans.isEmpty { Text("Nie znaleziono resztek.").foregroundStyle(.secondary) }
            }
            Divider()
            HStack {
                if let m = vm.message { Text(m).foregroundStyle(.secondary) }
                Spacer()
                let sel = vm.orphans.filter(\.selected)
                Text("Zaznaczono \(sel.count) · \(Fmt.bytes(sel.reduce(0) { $0 + $1.size }))")
                Button("Przenieś do Kosza") { confirmOrphans = true }
                    .buttonStyle(.glassProminent).tint(.red).disabled(sel.isEmpty)
            }
            .padding(14)
        }
        .alert("Przenieść zaznaczone resztki do Kosza?", isPresented: $confirmOrphans) {
            Button("Przenieś", role: .destructive) { vm.removeOrphans() }
            Button("Anuluj", role: .cancel) {}
        } message: {
            let risky = vm.orphans.filter { $0.selected && $0.risk != nil }
            Text(risky.isEmpty ? "Pliki trafią do Kosza – można je z niego przywrócić."
                 : "\(risky.count) z nich wymaga uwagi (np. \(risky.prefix(3).map(\.name).joined(separator: ", "))) – mogą należeć do aplikacji na odłączonym dysku albo zawierać Twoje dane. Trafią do Kosza.")
        }
        .onAppear { if vm.apps.isEmpty { vm.load() } }
    }
}
