import SwiftUI
import AppKit

struct AppUpdate: Identifiable {
    var id: URL { url }
    let url: URL
    let name: String
    let current: String
    let latest: String
    let download: URL?
}

/// Czyta kanał aktualizacji Sparkle (appcast) i zwraca najnowszą stabilną wersję.
final class AppcastParser: NSObject, XMLParserDelegate {
    struct Entry { var short: String?; var build: String?; var url: String?; var channel: String? }
    private(set) var entries: [Entry] = []
    private var current: Entry?
    private var text = ""

    static func parse(_ data: Data) -> [Entry] {
        let p = AppcastParser()
        let x = XMLParser(data: data)
        x.delegate = p
        x.parse()
        return p.entries
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String] = [:]) {
        text = ""
        if name == "item" { current = Entry() }
        if name == "enclosure", var c = current {
            c.url = c.url ?? a["url"]
            c.short = c.short ?? a["sparkle:shortVersionString"]
            c.build = c.build ?? a["sparkle:version"]
            current = c
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch name {
        case "sparkle:shortVersionString": if !t.isEmpty { current?.short = t }
        case "sparkle:version": if !t.isEmpty { current?.build = t }
        case "sparkle:channel": current?.channel = t
        case "item": if let c = current { entries.append(c) }; current = nil
        default: break
        }
    }
}

enum Updates {
    static func newer(_ a: String, than b: String) -> Bool {
        a.compare(b, options: .numeric) == .orderedDescending
    }

    static func check(_ url: URL) async -> AppUpdate? {
        guard let b = Bundle(url: url), let info = b.infoDictionary,
              let feed = (info["SUFeedURL"] as? String).flatMap(URL.init(string:)), feed.scheme?.hasPrefix("http") == true else { return nil }
        var req = URLRequest(url: feed, timeoutInterval: 12)
        req.setValue("CzystyDysk/\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1") Sparkle", forHTTPHeaderField: "User-Agent")
        guard let (data, _) = try? await URLSession.shared.data(for: req) else { return nil }
        let entries = AppcastParser.parse(data).filter { $0.channel == nil || $0.channel == "" || $0.channel == "release" }
        let curShort = info["CFBundleShortVersionString"] as? String ?? ""
        let curBuild = info["CFBundleVersion"] as? String ?? ""
        // najnowszy wpis wg numeru builda (Sparkle porównuje sparkle:version)
        guard let best = entries.max(by: { ($0.build ?? $0.short ?? "").compare($1.build ?? $1.short ?? "", options: .numeric) == .orderedAscending })
        else { return nil }
        let isNewer: Bool
        if let build = best.build, !curBuild.isEmpty, build.allSatisfy({ $0.isNumber || $0 == "." }), curBuild.allSatisfy({ $0.isNumber || $0 == "." }) {
            isNewer = newer(build, than: curBuild)
        } else if let s = best.short {
            isNewer = newer(s, than: curShort)
        } else { isNewer = false }
        guard isNewer else { return nil }
        let name = FS.fm.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        return AppUpdate(url: url, name: name, current: curShort.isEmpty ? curBuild : curShort,
                         latest: best.short ?? best.build ?? "?",
                         // otwieramy tylko adresy https – kanał aktualizacji nie może uruchomić innego schematu (file:, własne aplikacje)
                         download: best.url.flatMap(URL.init(string:)).flatMap { $0.scheme?.lowercased() == "https" ? $0 : nil })
    }

    static func allApps() -> [URL] {
        var out: [URL] = []
        for root in [URL(fileURLWithPath: "/Applications"), FS.h("Applications")] {
            for c in FS.children(root) {
                if c.pathExtension == "app" { out.append(c) }
                else if FS.isDir(c) && !FS.isSymlink(c) { out += FS.children(c).filter { $0.pathExtension == "app" } }
            }
        }
        return out
    }
}

@MainActor
final class UpdatesVM: ObservableObject {
    @Published var brewAvailable = Homebrew.brew != nil
    @Published var brewOutdated: [BrewPackage] = []
    @Published var brewCleanup: Int64 = 0
    @Published var brewBusy = false
    @Published var brewMessage: String?
    @Published var brewChecked = false

    func checkBrew() {
        guard brewAvailable, !brewBusy else { return }
        brewBusy = true
        Task.detached(priority: .userInitiated) {
            let o = Homebrew.outdated()
            let c = Homebrew.cleanupEstimate()
            await MainActor.run { self.brewOutdated = o; self.brewCleanup = c; self.brewBusy = false; self.brewChecked = true }
        }
    }

    /// brew upgrade (wszystko albo jeden pakiet) – może potrwać kilka minut.
    func brewUpgrade(_ p: BrewPackage? = nil) {
        brewBusy = true
        brewMessage = String(localized: "Aktualizowanie pakietów Homebrew… (może potrwać kilka minut)")
        Task.detached(priority: .userInitiated) {
            var args = ["upgrade"]
            if let p { args += p.cask ? ["--cask", p.name] : [p.name] }
            let r = Homebrew.run(args, timeout: 3600)
            await MainActor.run {
                self.brewMessage = r.status == 0 ? String(localized: "Homebrew: zaktualizowano.")
                    : String(localized: "Homebrew zakończył z błędem (\(r.status)). Część pakietów (np. wymagających hasła) zaktualizuj w Terminalu: brew upgrade")
                self.brewBusy = false
                self.checkBrew()
            }
        }
    }

    func brewCleanupRun() {
        brewBusy = true
        brewMessage = nil
        let est = brewCleanup
        Task.detached(priority: .userInitiated) {
            let r = Homebrew.run(["cleanup", "--prune=all"], timeout: 1800)
            if r.status == 0 { DeleteLog.add("brew cleanup", URL(fileURLWithPath: Homebrew.brew ?? "brew"), est) }
            await MainActor.run {
                self.brewMessage = r.status == 0 ? String(localized: "Homebrew: usunięto stare wersje i pobrane pliki (\(Fmt.bytes(est))).")
                    : String(localized: "brew cleanup zakończył z błędem (\(r.status)).")
                self.brewBusy = false
                self.checkBrew()
            }
        }
    }

    @Published var updates: [AppUpdate] = []
    @Published var checking = false
    @Published var checked = 0
    @Published var appStoreCount = 0
    @Published var lastCheck: Date?

    func check() {
        guard !checking else { return }
        checking = true
        updates = []
        Task.detached(priority: .userInitiated) {
            let apps = Updates.allApps()
            let mas = apps.filter { FS.exists($0.appendingPathComponent("Contents/_MASReceipt/receipt")) }.count
            let withFeed = apps.filter { (Bundle(url: $0)?.infoDictionary?["SUFeedURL"] as? String) != nil }
            var found: [AppUpdate] = []
            await withTaskGroup(of: AppUpdate?.self) { g in
                var it = withFeed.makeIterator()
                var running = 0
                while running < 8, let u = it.next() { g.addTask { await Updates.check(u) }; running += 1 }
                while let r = await g.next() {
                    if let r { found.append(r) }
                    if let u = it.next() { g.addTask { await Updates.check(u) } }
                }
            }
            let result = found.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            await MainActor.run {
                self.updates = result
                self.checked = withFeed.count
                self.appStoreCount = mas
                self.checking = false
                self.lastCheck = Date()
            }
        }
    }
}

struct UpdatesView: View {
    @ObservedObject var vm: UpdatesVM

    var body: some View {
        VStack(spacing: 0) {
            PaneHeader(title: String(localized: "Aktualizacje"), subtitle: String(localized: "Sprawdza nowe wersje aplikacji korzystających z kanału aktualizacji Sparkle. Aplikacje z App Store aktualizuje App Store.")) {
                Button { vm.check() } label: { Label(vm.checking ? String(localized: "Sprawdzanie…") : String(localized: "Sprawdź aktualizacje"), systemImage: "arrow.down.circle") }
                    .buttonStyle(.glassProminent).controlSize(.large).disabled(vm.checking)
            }
            List {
                if !vm.updates.isEmpty {
                    Section("Dostępne aktualizacje (\(vm.updates.count))") {
                        ForEach(vm.updates) { u in
                            HStack(spacing: 12) {
                                Image(nsImage: Icons.of(u.url.path)).resizable().frame(width: 32, height: 32)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(u.name).font(.headline)
                                    Text("\(u.current) → \(u.latest)").font(.callout).foregroundStyle(.secondary).monospacedDigit()
                                }
                                Spacer()
                                Button("Otwórz i zaktualizuj") { NSWorkspace.shared.open(u.url) }
                                    .help("Aplikacja sama zaproponuje aktualizację (menu aplikacji → Sprawdź uaktualnienia)")
                                if let d = u.download {
                                    Button("Pobierz") { NSWorkspace.shared.open(d) }
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }
                if vm.brewAvailable {
                    Section {
                        if vm.brewBusy {
                            HStack { ProgressView().controlSize(.small); Text(vm.brewMessage ?? String(localized: "Sprawdzanie Homebrew…")).foregroundStyle(.secondary) }
                        } else {
                            if let m = vm.brewMessage { Text(m).foregroundStyle(.secondary) }
                            if vm.brewCleanup > 0 {
                                HStack {
                                    Label("Stare wersje i pobrane pakiety: \(Fmt.bytes(vm.brewCleanup))", systemImage: "trash")
                                    Spacer()
                                    Button("Wyczyść (brew cleanup)") { vm.brewCleanupRun() }
                                }
                            }
                            if vm.brewOutdated.isEmpty && vm.brewChecked {
                                Text("Wszystkie pakiety Homebrew są aktualne.").foregroundStyle(.secondary)
                            }
                            ForEach(vm.brewOutdated) { p in
                                HStack {
                                    Image(systemName: p.cask ? "app.badge" : "terminal").foregroundStyle(.secondary).frame(width: 20)
                                    Text(p.name)
                                    Spacer()
                                    Text("\(p.installed) → \(p.latest)").font(.callout).foregroundStyle(.secondary).monospacedDigit()
                                    Button("Aktualizuj") { vm.brewUpgrade(p) }.controlSize(.small)
                                }
                            }
                        }
                    } header: {
                        HStack {
                            Text("Homebrew (\(vm.brewOutdated.count))")
                            Spacer()
                            if !vm.brewOutdated.isEmpty && !vm.brewBusy {
                                Button("Aktualizuj wszystko") { vm.brewUpgrade() }.controlSize(.small)
                            }
                        }
                    }
                }
                if vm.appStoreCount > 0 {
                    Section("App Store") {
                        HStack {
                            Text("\(vm.appStoreCount) aplikacji z App Store – aktualizacje sprawdza App Store.")
                            Spacer()
                            Button("Otwórz aktualizacje w App Store") {
                                NSWorkspace.shared.open(URL(string: "macappstore://showUpdatesPage")!)
                            }
                        }
                    }
                }
            }
            .overlay {
                if vm.checking { ProgressView("Sprawdzanie kanałów aktualizacji…") }
                else if vm.lastCheck == nil { Text("Kliknij „Sprawdź aktualizacje”.").foregroundStyle(.secondary) }
                else if vm.updates.isEmpty && vm.appStoreCount == 0 { Text("Wszystko aktualne.").foregroundStyle(.secondary) }
            }
            Divider()
            HStack {
                if let d = vm.lastCheck {
                    Text("Sprawdzono \(vm.checked) aplikacji z kanałem Sparkle · \(d.formatted(date: .omitted, time: .shortened))")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Aktualizacje macOS…") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Software-Update-Settings.extension")!)
                }
            }
            .padding(14)
        }
        .onAppear { if vm.lastCheck == nil { vm.check() }; if !vm.brewChecked { vm.checkBrew() } }
    }
}
