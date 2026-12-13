import SwiftUI
import AppKit
import Combine

struct CleanItem: Identifiable {
    let id = UUID()
    let url: URL
    var name: String
    let size: Int64
    var selected: Bool
    let mode: CleanMode
    var note: String? = nil
    /// dodatkowe pliki usuwane razem z głównym (np. History + History-journal)
    var extra: [URL] = []
    /// polecenie SQL dla trybu .sqlite (np. czyszczenie historii Firefoksa bez ruszania zakładek)
    var sql: String? = nil
    /// powód, dla którego pozycja może być ważna – wtedy jest domyślnie odznaczona i wymaga osobnego potwierdzenia
    var risk: String? = nil
}

struct CategoryDef {
    let id: String
    let title: String
    let detail: String
    let icon: String
    let tint: Color
    let defaultOn: Bool
    let needsFDA: Bool
    /// identyfikator aplikacji, która musi być zamknięta przed czyszczeniem (prefiks)
    var appPrefix: String? = nil
    /// ukryj kategorię, gdy nic nie znaleziono (np. przeglądarka niezainstalowana)
    var hideWhenEmpty = false
    let scan: () -> [CleanItem]
}

struct CategoryResult: Identifiable {
    let def: CategoryDef
    var items: [CleanItem]
    var blocked = false
    var expanded = false
    var id: String { def.id }
    var selectedSize: Int64 { items.filter(\.selected).reduce(0) { $0 + $1.size } }
    var totalSize: Int64 { items.reduce(0) { $0 + $1.size } }
    var allSelected: Bool { !items.isEmpty && items.allSatisfy(\.selected) }
    var anySelected: Bool { items.contains(where: \.selected) }
    var riskyCount: Int { items.filter { $0.risk != nil }.count }
}

// MARK: - Definicje kategorii

enum Categories {
    /// Foldery w ~/Library/Caches, których nie ruszamy (system / osobne kategorie).
    static let cacheExcluded: Set<String> = [
        "com.apple.HomeKit", "CloudKit", "com.apple.ap.adprivacyd", "FamilyCircle", "com.apple.containermanagerd",
        "com.apple.homed", "com.apple.findmy.fmipcore", "com.apple.Safari.SafeBrowsing", "com.apple.akd",
        "com.apple.iCloudHelper", "com.apple.bird", "com.apple.nsurlsessiond", "PassKit", "GeoServices",
        // osobna kategoria „narzędzia programisty”
        "Homebrew", "pip", "Yarn", "CocoaPods", "composer", "go-build", "ms-playwright", "pypoetry", "pnpm",
        "pl.czystydysk.app", "pl.vizim.czystydysk",
    ]

    static var devCaches: [(String, URL)] {
        [
            ("Homebrew", FS.lib("Caches/Homebrew")),
            ("npm", FS.h(".npm/_cacache")),
            ("Yarn", FS.lib("Caches/Yarn")),
            (String(localized: "Yarn Berry"), FS.h(".yarn/berry/cache")),
            (String(localized: "pnpm (cache metadanych)"), FS.lib("Caches/pnpm")),
            ("Bun", FS.h(".bun/install/cache")),
            ("pip", FS.lib("Caches/pip")),
            (String(localized: "pip (~/.cache)"), FS.h(".cache/pip")),
            ("uv", FS.h(".cache/uv")),
            ("Poetry", FS.lib("Caches/pypoetry")),
            ("Composer", FS.lib("Caches/composer")),
            (String(localized: "Composer (~/.composer)"), FS.h(".composer/cache")),
            (String(localized: "Composer (~/.cache)"), FS.h(".cache/composer")),
            ("Gradle", FS.h(".gradle/caches")),
            ("CocoaPods", FS.lib("Caches/CocoaPods")),
            (String(localized: "Go build"), FS.lib("Caches/go-build")),
            (String(localized: "Cargo (pobrane paczki)"), FS.h(".cargo/registry/cache")),
            (String(localized: "Playwright (przeglądarki testowe)"), FS.lib("Caches/ms-playwright")),
        ]
    }

    static func displayName(_ u: URL) -> String {
        let n = u.lastPathComponent
        if let app = FS.appName(forBundleId: n) { return String(localized: "\(app)  ·  \(n)") }
        return n
    }

    static func dirItems(_ dir: URL, mode: CleanMode, on: Bool, exclude: Set<String> = [],
                         minSize: Int64 = 4096, prefix: String = "") -> [CleanItem] {
        FS.children(dir).compactMap { u -> CleanItem? in
            let n = u.lastPathComponent
            if n == ".DS_Store" || n == ".localized" || exclude.contains(n) || FS.isSymlink(u) { return nil }
            let s = FS.size(of: u)
            guard s >= minSize else { return nil }
            let m: CleanMode = (mode == .contents && !FS.isDir(u)) ? .permanent : mode
            return CleanItem(url: u, name: prefix + displayName(u), size: s, selected: on, mode: m)
        }
    }

    /// Nazwy folderów pamięci podręcznej Chromium/Electron.
    static let chromiumCacheNames: Set<String> = ["Cache", "Code Cache", "GPUCache", "DawnCache", "DawnGraphiteCache",
                                                   "DawnWebGPUCache", "ShaderCache", "GrShaderCache", "GraphiteDawnCache"]

    /// Cache w ~/Library/Application Support: tylko w folderach wyglądających na profil Chromium/Electron
    /// (obok jest „Local State”, „Preferences”, „Cookies”, „Network” lub „Local Storage”).
    static func appSupportCaches() -> [CleanItem] {
        let support = FS.lib("Application Support")
        let markers = ["Local State", "Preferences", "Cookies", "Network", "Local Storage", "Session Storage"]
        func isChromiumProfile(_ d: URL) -> Bool { markers.contains { FS.exists(d.appendingPathComponent($0)) } }
        var found: [URL] = []
        func visit(_ d: URL, depth: Int) {
            guard depth <= 3, !FS.isSymlink(d) else { return }
            let kids = FS.children(d).filter { FS.isDir($0) && !FS.isSymlink($0) }
            let profile = isChromiumProfile(d)
            for k in kids {
                let n = k.lastPathComponent
                if profile && chromiumCacheNames.contains(n) { found.append(k); continue }
                if profile && n == "Service Worker" {
                    found += ["CacheStorage", "ScriptCache"].map { k.appendingPathComponent($0) }.filter(FS.isDir)
                    continue
                }
                // nie wchodzimy w dane, które nie są cache
                if ["Blackmagic Design", "MobileSync", "AddressBook", "CallHistoryDB", "Knowledge", "com.apple.TCC"].contains(n) { continue }
                visit(k, depth: depth + 1)
            }
        }
        visit(support, depth: 0)
        found += [support.appendingPathComponent("Spotify/PersistentCache/Storage"),
                  FS.h("Dropbox/.dropbox.cache")].filter(FS.isDir)
        return found.compactMap { u -> CleanItem? in
            let s = FS.size(of: u)
            guard s >= 1_000_000 else { return nil }
            let rel = u.path.replacingOccurrences(of: support.path + "/", with: "")
                .replacingOccurrences(of: FS.h("").path + "/", with: "~/")
            return CleanItem(url: u, name: rel, size: s, selected: true, mode: .contents)
        }.sorted { $0.size > $1.size }
    }

    /// Zrzuty i nagrania ekranu z folderu ustawionego w systemie (domyślnie Biurko).
    static func screenshots() -> [CleanItem] {
        var dir = FS.h("Desktop")
        if let loc = UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location"), !loc.isEmpty {
            let u = URL(fileURLWithPath: (loc as NSString).expandingTildeInPath)
            if FS.isDir(u) { dir = u }
        }
        let prefixes = ["Zrzut ekranu", "Nagranie ekranu", "Screenshot", "Screen Shot", "Screen Recording"]
        let exts: Set<String> = ["png", "jpg", "jpeg", "heic", "tiff", "pdf", "mov", "mp4"]
        var dirs = [dir]
        if dir != FS.h("Desktop") { dirs.append(FS.h("Desktop")) }
        return dirs.flatMap { FS.children($0) }.filter { u in
            exts.contains(u.pathExtension.lowercased()) && prefixes.contains { u.lastPathComponent.hasPrefix($0) }
        }.map {
            CleanItem(url: $0, name: $0.lastPathComponent, size: FS.size(of: $0), selected: false, mode: .trash,
                      note: Fmt.date(FS.modDate($0)), risk: String(localized: "Twój plik – sprawdź, czy go nie potrzebujesz."))
        }.sorted { $0.size > $1.size }
    }

    static var all: [CategoryDef] { base + [ResolveClean.smart] }

    static let base: [CategoryDef] = [
        CategoryDef(id: "caches", title: String(localized: "Pamięć podręczna aplikacji"),
                    detail: String(localized: "Pliki tymczasowe, które aplikacje odtworzą same. Najlepiej zamknąć wcześniej przeglądarki."),
                    icon: "archivebox.fill", tint: .blue, defaultOn: true, needsFDA: false) {
            dirItems(FS.lib("Caches"), mode: .contents, on: true, exclude: cacheExcluded, minSize: 512 * 1024)
        },
        CategoryDef(id: "sandbox", title: String(localized: "Pamięć podręczna aplikacji z App Store"),
                    detail: String(localized: "Cache aplikacji działających w piaskownicy (Safari, Poczta, aplikacje z App Store)."),
                    icon: "square.stack.3d.up.fill", tint: .cyan, defaultOn: true, needsFDA: true) {
            FS.children(FS.lib("Containers")).compactMap { c -> CleanItem? in
                let caches = c.appendingPathComponent("Data/Library/Caches")
                guard FS.isDir(caches) else { return nil }
                let s = FS.size(of: caches)
                guard s >= 1_000_000 else { return nil }
                return CleanItem(url: caches, name: displayName(c), size: s, selected: true, mode: .contents)
            }
        },
        CategoryDef(id: "logs", title: String(localized: "Logi i raporty awarii"),
                    detail: String(localized: "Dzienniki aplikacji i raporty diagnostyczne w Twoim folderze Biblioteka."),
                    icon: "doc.text.fill", tint: .gray, defaultOn: true, needsFDA: false) {
            dirItems(FS.lib("Logs"), mode: .contents, on: true, exclude: ["CzystyDysk.log"], minSize: 1)
        },
        CategoryDef(id: "brokenPrefs", title: String(localized: "Uszkodzone pliki ustawień"),
                    detail: "Pliki .plist, których nie da się odczytać – potrafią powodować błędy aplikacji. Trafią do Kosza, aplikacja utworzy nowe.",
                    icon: "exclamationmark.triangle.fill", tint: .yellow, defaultOn: true, needsFDA: false, hideWhenEmpty: true) {
            let dirs = [FS.lib("Preferences"), FS.lib("Preferences/ByHost")]
            return dirs.flatMap { FS.children($0) }.filter { $0.pathExtension == "plist" }.compactMap { f -> CleanItem? in
                guard let data = try? Data(contentsOf: f), !data.isEmpty else { return nil }   // nieczytelne z braku uprawnień – pomiń
                if (try? PropertyListSerialization.propertyList(from: data, format: nil)) != nil { return nil }
                return CleanItem(url: f, name: f.lastPathComponent, size: FS.size(of: f), selected: true, mode: .trash)
            }
        },
        CategoryDef(id: "trash", title: String(localized: "Kosz"),
                    detail: String(localized: "Pliki, które już usunięto do Kosza – trwałe opróżnienie."),
                    icon: "trash.fill", tint: .red, defaultOn: true, needsFDA: false) {
            var out: [CleanItem] = []
            if let items = FS.childrenOrNil(FS.h(".Trash")) {
                out = items.filter { $0.lastPathComponent != ".DS_Store" }.map { u in
                    var it = CleanItem(url: u, name: u.lastPathComponent, size: FS.size(of: u), selected: true, mode: .permanent)
                    let added = (try? u.resourceValues(forKeys: [.addedToDirectoryDateKey]))?.addedToDirectoryDate ?? FS.modDate(u)
                    if let a = added, Date().timeIntervalSince(a) < 7 * 86_400 {
                        let d = max(0, Int(Date().timeIntervalSince(a) / 86_400))
                        it.risk = d == 0 ? String(localized: "Wyrzucone do Kosza dzisiaj – usunięcie z Kosza jest nieodwracalne.")
                            : String(localized: "Wyrzucone do Kosza \(d) dni temu – usunięcie z Kosza jest nieodwracalne.")
                    }
                    return it
                }
            } else {
                out = [CleanItem(url: FS.h(".Trash"), name: String(localized: "Opróżnij Kosz przez Findera"),
                                 size: 0, selected: true, mode: .emptyTrashViaFinder,
                                 note: String(localized: "Rozmiar nieznany – nadaj Pełny dostęp do dysku, by go zobaczyć"))]
            }
            // Kosze na dyskach zewnętrznych (/Volumes/X/.Trashes/<uid>)
            for vol in FS.children(URL(fileURLWithPath: "/Volumes")) where !FS.isSymlink(vol) {
                let t = vol.appendingPathComponent(".Trashes/\(getuid())")
                for f in FS.childrenOrNil(t) ?? [] where f.lastPathComponent != ".DS_Store" {
                    out.append(CleanItem(url: f, name: f.lastPathComponent, size: FS.size(of: f), selected: true, mode: .permanent,
                                         note: String(localized: "Kosz na dysku „\(vol.lastPathComponent)”")))
                }
            }
            return out
        },
        CategoryDef(id: "xcode", title: String(localized: "Xcode i symulatory"),
                    detail: String(localized: "DerivedData, wsparcie urządzeń, cache symulatorów i podglądów. Archiwa – tylko po zaznaczeniu."),
                    icon: "hammer.fill", tint: .orange, defaultOn: true, needsFDA: false) {
            let dev = FS.lib("Developer")
            var r: [CleanItem] = []
            r += dirItems(dev.appendingPathComponent("Xcode/DerivedData"), mode: .permanent, on: true, prefix: String(localized: "DerivedData: "))
            for os in ["iOS", "watchOS", "tvOS", "visionOS", "macOS"] {
                r += dirItems(dev.appendingPathComponent("Xcode/\(os) DeviceSupport"), mode: .permanent, on: true,
                              prefix: String(localized: "\(os) DeviceSupport: "))
            }
            r += dirItems(dev.appendingPathComponent("Xcode/iOS Device Logs"), mode: .permanent, on: true, prefix: String(localized: "Logi urządzeń: "))
            r += dirItems(dev.appendingPathComponent("Xcode/DocumentationCache"), mode: .permanent, on: true, prefix: String(localized: "Dokumentacja (cache): "))
            r += dirItems(dev.appendingPathComponent("CoreSimulator/Caches"), mode: .contents, on: true, prefix: String(localized: "Symulatory – cache: "))
            r += dirItems(dev.appendingPathComponent("Xcode/UserData/Previews"), mode: .contents, on: true, prefix: String(localized: "Podglądy SwiftUI: "))
            r += dirItems(dev.appendingPathComponent("Xcode/Archives"), mode: .trash, on: false, prefix: String(localized: "Archiwum: ")).map {
                var i = $0; i.risk = String(localized: "Archiwum wydanej wersji – potrzebne do analizy awarii i ponownej wysyłki do App Store."); return i
            }
            return r
        },
        CategoryDef(id: "dev", title: String(localized: "Narzędzia programisty"),
                    detail: String(localized: "Cache menedżerów pakietów (Homebrew, npm, pip, Composer, Gradle…). Pobiorą się ponownie w razie potrzeby."),
                    icon: "terminal.fill", tint: .purple, defaultOn: true, needsFDA: false) {
            devCaches.compactMap { (name, u) -> CleanItem? in
                guard FS.isDir(u) else { return nil }
                let s = FS.size(of: u)
                guard s >= 1_000_000 else { return nil }
                return CleanItem(url: u, name: name, size: s, selected: true, mode: .contents)
            }
        },
        CategoryDef(id: "mail", title: String(localized: "Załączniki otwierane w Poczcie"),
                    detail: String(localized: "Kopie załączników zapisane przy podglądzie – oryginały zostają w wiadomościach."),
                    icon: "paperclip", tint: .teal, defaultOn: true, needsFDA: true) {
            dirItems(FS.lib("Containers/com.apple.mail/Data/Library/Mail Downloads"), mode: .trash, on: true, minSize: 1).map { item in
                var i = item
                // załącznik edytowany po otwarciu może zawierać zmiany, których nie ma w wiadomości
                let v = try? i.url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
                if let c = v?.creationDate, let m = v?.contentModificationDate, m.timeIntervalSince(c) > 120 {
                    i.risk = String(localized: "Plik był edytowany po otwarciu z Poczty – może zawierać Twoje zmiany, których nie ma w wiadomości.")
                }
                return i
            }
        },
        CategoryDef(id: "appSupportCache", title: String(localized: "Pamięć podręczna przeglądarek i aplikacji Electron"),
                    detail: String(localized: "Cache w Application Support: Chrome, Edge, Brave, Slack, Discord, VS Code, Teams, Spotify… Odtworzy się sam. Najlepiej zamknąć te aplikacje wcześniej."),
                    icon: "globe.badge.chevron.backward", tint: .blue, defaultOn: true, needsFDA: false) {
            appSupportCaches()
        },
        CategoryDef(id: "languages", title: String(localized: "Nieużywane języki aplikacji"),
                    detail: String(localized: "Tłumaczenia aplikacji na języki, których nie używasz (zostają języki z Ustawień systemowych i angielski). Podpis aplikacji pozostaje ważny. Aktualizacja aplikacji może je przywrócić."),
                    icon: "character.bubble.fill", tint: .mint, defaultOn: false, needsFDA: false) {
            Languages.scan()
        },
        CategoryDef(id: "screenshots", title: String(localized: "Zrzuty i nagrania ekranu"),
                    detail: String(localized: "Zrzuty ekranu ze wskazanego w systemie miejsca (zwykle Biurko). Przejrzyj listę – trafią do Kosza."),
                    icon: "camera.viewfinder", tint: .pink, defaultOn: false, needsFDA: false, hideWhenEmpty: true) {
            screenshots()
        },
        CategoryDef(id: "installers", title: String(localized: "Instalatory i pliki aktualizacji"),
                    detail: String(localized: "Pliki .dmg/.pkg/.iso/.xip w Pobranych, pobrane instalatory macOS i oprogramowanie iPhone/iPad (.ipsw). Trafią do Kosza."),
                    icon: "shippingbox.fill", tint: .brown, defaultOn: false, needsFDA: false) {
            let exts: Set<String> = ["dmg", "pkg", "mpkg", "iso", "xip"]
            var out = FS.children(FS.h("Downloads")).filter { exts.contains($0.pathExtension.lowercased()) }.map {
                CleanItem(url: $0, name: $0.lastPathComponent, size: FS.size(of: $0), selected: false, mode: .trash,
                          note: String(localized: "Pobrano: ") + Fmt.date(FS.modDate($0)),
                          risk: String(localized: "Może to być jedyna kopia instalatora (np. kupionego programu lub starszej wersji)."))
            }
            for a in FS.children(URL(fileURLWithPath: "/Applications")) where a.lastPathComponent.hasPrefix("Install macOS") {
                out.append(CleanItem(url: a, name: a.deletingPathExtension().lastPathComponent, size: FS.size(of: a), selected: false,
                                     mode: .trash, note: String(localized: "Instalator systemu – można go pobrać ponownie")))
            }
            for d in ["iPhone Software Updates", "iPad Software Updates", "iPod Software Updates"] {
                for f in FS.children(FS.lib("iTunes/\(d)")) where f.pathExtension == "ipsw" {
                    out.append(CleanItem(url: f, name: f.lastPathComponent, size: FS.size(of: f), selected: false, mode: .trash,
                                         note: String(localized: "Oprogramowanie urządzenia – Finder pobierze je ponownie")))
                }
            }
            return out
        },
        CategoryDef(id: "iosBackups", title: String(localized: "Kopie zapasowe iPhone / iPad"),
                    detail: String(localized: "Lokalne kopie urządzeń z Findera. Usuń tylko te, których nie potrzebujesz. Trafią do Kosza."),
                    icon: "iphone", tint: .indigo, defaultOn: false, needsFDA: true) {
            FS.children(FS.lib("Application Support/MobileSync/Backup")).compactMap { b -> CleanItem? in
                guard FS.isDir(b) else { return nil }
                let info = NSDictionary(contentsOf: b.appendingPathComponent("Info.plist"))
                let device = info?["Device Name"] as? String ?? b.lastPathComponent
                let date = info?["Last Backup Date"] as? Date
                return CleanItem(url: b, name: device, size: FS.size(of: b), selected: false, mode: .trash,
                                 note: String(localized: "Ostatnia kopia: ") + Fmt.date(date ?? FS.modDate(b)),
                                 risk: String(localized: "Może to być jedyna kopia danych tego urządzenia (zdjęcia, wiadomości, ustawienia)."))
            }
        },
    ]
}

// MARK: - Model

enum ScanIntent { case report, clean }

@MainActor
final class CleanupVM: ObservableObject {
    let categories: [CategoryDef]
    private var defaults: [UUID: Bool] = [:]
    init(categories: [CategoryDef]) { self.categories = categories }

    @Published var results: [CategoryResult] = []
    @Published var scanning = false
    @Published var cleaning = false
    @Published var progressText = ""
    @Published var lastFreed: Int64?
    @Published var failures: [String] = []
    @Published var hasScanned = false
    @Published var intent: ScanIntent = .report
    /// okno z listą tego, co zostanie wyczyszczone
    @Published var showReview = false

    var selectedSize: Int64 { results.reduce(0) { $0 + $1.selectedSize } }
    var anySelected: Bool { results.contains(where: \.anySelected) }
    var totalFound: Int64 { results.reduce(0) { $0 + $1.totalSize } }
    var selectedCount: Int { results.reduce(0) { $0 + $1.items.filter(\.selected).count } }

    func scan(_ intent: ScanIntent) {
        guard !scanning, !cleaning else { return }
        self.intent = intent
        scanning = true
        results = []
        failures = []
        lastFreed = nil
        let fda = FS.hasFullDiskAccess
        let order = categories.map(\.id)
        let cats = categories
        Task.detached(priority: .userInitiated) {
            await withTaskGroup(of: CategoryResult.self) { group in
                for def in cats {
                    group.addTask {
                        if def.needsFDA && !fda { return CategoryResult(def: def, items: [], blocked: true) }
                        var items = def.scan().filter { !IgnoreList.contains($0.url) }.sorted { $0.size > $1.size }
                        if !def.defaultOn { for i in items.indices { items[i].selected = false } }
                        for i in items.indices where items[i].risk != nil { items[i].selected = false }
                        return CategoryResult(def: def, items: items)
                    }
                }
                for await r in group {
                    await MainActor.run {
                        self.results.append(r)
                        self.results.sort { (order.firstIndex(of: $0.id) ?? 0) < (order.firstIndex(of: $1.id) ?? 0) }
                    }
                }
            }
            await MainActor.run {
                self.defaults = Dictionary(uniqueKeysWithValues: self.results.flatMap { $0.items }.map { ($0.id, $0.selected) })
                self.scanning = false
                self.hasScanned = true
                if self.intent == .clean && !self.results.allSatisfy({ $0.items.isEmpty }) {
                    self.showReview = true
                }
            }
        }
    }

    /// „Zawsze pomijaj” – zapamiętaj ścieżkę i usuń pozycję z wyników.
    func ignore(_ url: URL) {
        IgnoreList.add(url)
        for c in results.indices { results[c].items.removeAll { $0.url == url } }
    }

    /// „Zaznacz wszystko” nie zaznacza pozycji wymagających weryfikacji – te trzeba wybrać pojedynczo.
    func setAll(_ v: Bool) {
        for c in results.indices {
            for i in results[c].items.indices where !v || results[c].items[i].risk == nil {
                results[c].items[i].selected = v
            }
        }
    }

    /// Zaznaczone pozycje, które mogą być ważne – wymagają osobnego potwierdzenia.
    var selectedRisky: [CleanItem] { results.flatMap { $0.items.filter { $0.selected && $0.risk != nil } } }
    var selectedPermanent: [CleanItem] { results.flatMap { $0.items.filter { $0.selected && $0.mode != .trash } } }
    var selectedToTrash: [CleanItem] { results.flatMap { $0.items.filter { $0.selected && $0.mode == .trash } } }

    func deselectRisky() {
        for c in results.indices { for i in results[c].items.indices where results[c].items[i].risk != nil { results[c].items[i].selected = false } }
    }

    func restoreDefaults() {
        for c in results.indices {
            for i in results[c].items.indices {
                results[c].items[i].selected = defaults[results[c].items[i].id] ?? false
            }
        }
    }

    /// Uruchomione aplikacje, które trzeba zamknąć przed czyszczeniem zaznaczonych kategorii.
    var blockers: [NSRunningApplication] {
        let prefixes = results.filter(\.anySelected).compactMap(\.def.appPrefix)
        guard !prefixes.isEmpty else { return [] }
        return NSWorkspace.shared.runningApplications.filter { app in
            let id = app.bundleIdentifier ?? ""
            return prefixes.contains { id.hasPrefix($0) }
        }
    }

    func quitBlockers() {
        for a in blockers { a.terminate() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.objectWillChange.send() }
    }

    func clean() {
        let jobs = results.flatMap { $0.items.filter(\.selected) }
        guard !jobs.isEmpty else { return }
        showReview = false
        cleaning = true
        Task.detached(priority: .userInitiated) {
            var freed: Int64 = 0
            var fails: [String] = []
            for (i, it) in jobs.enumerated() {
                await MainActor.run { self.progressText = String(localized: "\(i + 1) / \(jobs.count): \(it.name)") }
                if it.mode == .parts {
                    var ok = true
                    for x in it.extra where FS.exists(x) {
                        let r = FS.delete(x, mode: .permanent)
                        freed += r.freed
                        ok = ok && r.ok
                    }
                    if !ok { fails.append(it.url.path + String(localized: " – brak zgody: Ustawienia systemowe › Prywatność › Zarządzanie aplikacjami")) }
                    continue
                }
                if it.mode == .sqlite {
                    let r = FS.runSQL(it.url, it.sql ?? "")
                    freed += r.freed
                    if !r.ok { fails.append(it.url.path) }
                    continue
                }
                let r = FS.delete(it.url, mode: it.mode)
                freed += r.freed
                if !r.ok { fails.append(it.url.path) }
                for x in it.extra where FS.exists(x) { freed += FS.delete(x, mode: it.mode).freed }
            }
            let total = freed
            let failed = fails
            await MainActor.run {
                Prefs.totalFreed += total
                self.cleaning = false
                self.scan(.report)      // odśwież wynik – pokaże, co jeszcze zostało
                self.lastFreed = total
                self.failures = failed
            }
        }
    }
}

// MARK: - Widok

struct CleanupView: View {
    @ObservedObject var vm: CleanupVM
    var title = String(localized: "Sprzątanie")
    var subtitle = String(localized: "Pamięć podręczna, logi, Kosz, śmieci po narzędziach – rzeczy, które można bezpiecznie usunąć.")
    var info: String? = nil
    @EnvironmentObject var disk: DiskMonitor

    var visible: Binding<[CategoryResult]> { $vm.results }

    var body: some View {
        VStack(spacing: 0) {
            PaneHeader(title: title, subtitle: subtitle) {
                HStack(spacing: 10) {
                    Button { vm.scan(.report) } label: {
                        Label("Skanuj", systemImage: "magnifyingglass")
                    }
                    .help("Tylko pokazuje, co zajmuje miejsce – niczego nie usuwa")
                    Button { vm.scan(.clean) } label: {
                        Label("Skanuj i wyczyść", systemImage: "sparkles")
                    }
                    .buttonStyle(.glassProminent)
                    .help("Skanuje, a potem pokazuje listę do wyczyszczenia – możesz odznaczyć, co zostawić")
                }
                .controlSize(.large)
                .disabled(vm.scanning || vm.cleaning)
            }

            if !FS.hasFullDiskAccess && vm.categories.contains(where: \.needsFDA) { FDABanner() }
            if let info {
                Label(info, systemImage: "info.circle").font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20).padding(.bottom, 8)
            }

            if vm.results.isEmpty && !vm.scanning {
                VStack(spacing: 12) {
                    Image(systemName: "sparkles").font(.system(size: 54))
                        .foregroundStyle(.linearGradient(colors: [.teal, .blue], startPoint: .top, endPoint: .bottom))
                    Text("Wybierz tryb").font(.title2.bold())
                    HStack(alignment: .top, spacing: 16) {
                        ModeCard(icon: "magnifyingglass", title: String(localized: "Skanuj"),
                                 text: String(localized: "Tylko raport: pokaże, co zajmuje miejsce i co można usunąć. Niczego nie usuwa.")) { vm.scan(.report) }
                        ModeCard(icon: "sparkles", title: String(localized: "Skanuj i wyczyść"),
                                 text: String(localized: "Po skanie zobaczysz listę wszystkiego, co zostanie wyczyszczone, i odznaczysz to, co chcesz zostawić.")) { vm.scan(.clean) }
                    }
                    .frame(maxWidth: 640)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                if vm.hasScanned && !vm.scanning { ScanReport(vm: vm) }
                List {
                    ForEach($vm.results) { $r in
                        if !(r.def.hideWhenEmpty && r.items.isEmpty) {
                            CategoryRow(result: $r, selectable: false, onIgnore: { vm.ignore($0) })
                        }
                    }
                    if vm.scanning {
                        HStack {
                            ProgressView().controlSize(.small)
                            Text(vm.intent == .clean ? "Skanowanie… potem pokażę listę do wyczyszczenia." : "Skanowanie…")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .listStyle(.inset(alternatesRowBackgrounds: false))
            }

            Divider()
            HStack(spacing: 14) {
                if vm.cleaning {
                    ProgressView().controlSize(.small)
                    Text(vm.progressText).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                } else if let f = vm.lastFreed {
                    Label("Wyczyszczono – zwolniono \(Fmt.bytes(f))", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    if !vm.failures.isEmpty {
                        Text("· \(vm.failures.count) elementów pominięto (w użyciu lub brak uprawnień)")
                            .foregroundStyle(.secondary).help(vm.failures.joined(separator: "\n"))
                    }
                } else if vm.hasScanned {
                    Text("Tryb raportu – nic nie zostało usunięte.").foregroundStyle(.secondary)
                }
                Spacer()
                if vm.hasScanned && !vm.scanning {
                    Button("Przejdź do czyszczenia…") { vm.showReview = true }
                        .controlSize(.large)
                        .disabled(vm.cleaning || vm.totalFound == 0 && !vm.anySelected)
                }
            }
            .padding(14)
        }
        .sheet(isPresented: $vm.showReview) {
            CleanReviewSheet(vm: vm)
        }
        .onChange(of: vm.cleaning) { _, c in if !c { disk.refresh() } }
    }
}

/// Raport „co jest nie tak” po skanie.
struct ScanReport: View {
    @ObservedObject var vm: CleanupVM
    @EnvironmentObject var disk: DiskMonitor

    var findings: [(String, String, Color)] {
        var f: [(String, String, Color)] = []
        let lowGB = Prefs.int("lowSpaceGB", 20)
        let free = disk.info.freeWithPurgeable
        if free < Int64(lowGB) * 1_000_000_000 {
            f.append(("exclamationmark.triangle.fill", String(localized: "Mało wolnego miejsca: \(Fmt.bytes(free))"), .red))
        } else {
            f.append(("checkmark.circle.fill", String(localized: "Wolne miejsce: \(Fmt.bytes(free))"), .green))
        }
        for r in vm.results.sorted(by: { $0.totalSize > $1.totalSize }) where r.totalSize >= 200_000_000 {
            f.append((r.def.icon, String(localized: "\(r.def.title): \(Fmt.bytes(r.totalSize))"), r.totalSize >= 1_000_000_000 ? .orange : .secondary))
        }
        let blocked = vm.results.filter(\.blocked)
        if !blocked.isEmpty {
            f.append(("lock.fill", String(localized: "Nie sprawdzono \(blocked.count) kategorii – brak Pełnego dostępu do dysku"), .orange))
        }
        return f
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("Do odzyskania:").font(.title3)
                Text(Fmt.bytes(vm.totalFound)).font(.title.bold()).monospacedDigit()
                Spacer()
            }
            FlowChips(items: findings)
        }
        .padding(18)
        .glassEffect(.regular, in: .rect(cornerRadius: 22, style: .continuous))
        .padding(.horizontal, 24).padding(.bottom, 8)
    }
}

struct FlowChips: View {
    let items: [(String, String, Color)]
    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 280), alignment: .leading)], alignment: .leading, spacing: 6) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, it in
                Label(it.1, systemImage: it.0).foregroundStyle(it.2).font(.callout)
            }
        }
    }
}

struct ModeCard: View {
    let icon: String
    let title: String
    let text: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                Image(systemName: icon).font(.title).foregroundStyle(.tint)
                Text(title).font(.headline)
                Text(text).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .padding(20)
            .frame(maxWidth: .infinity, minHeight: 150, alignment: .topLeading)
            .contentShape(Rectangle())
            .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 24, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

/// Lista tego, co zostanie wyczyszczone – użytkownik odznacza to, co chce zostawić.
struct CleanReviewSheet: View {
    @ObservedObject var vm: CleanupVM
    @Environment(\.dismiss) private var dismiss
    @Local private var confirmRisky = false
    private let tick = Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Co zostanie wyczyszczone").font(.title2.bold())
                Text("Odznacz wszystko, co chcesz zostawić. Rozwiń kategorię, by wybrać pojedyncze pozycje.")
                    .foregroundStyle(.secondary)
                Label("Pozycje oznaczone \u{201E}do weryfikacji\u{201D} mogą być ważne – są odznaczone i nie zaznacza ich \u{201E}Zaznacz wszystko\u{201D}. Wybierz je ręcznie, jeśli na pewno ich nie potrzebujesz.",
                      systemImage: "checkmark.shield.fill")
                    .font(.callout).foregroundStyle(.secondary).padding(.top, 2)
                HStack(spacing: 8) {
                    Button("Zaznacz wszystko") { vm.setAll(true) }
                    Button("Odznacz wszystko") { vm.setAll(false) }
                    Button("Przywróć domyślne") { vm.restoreDefaults() }
                    Spacer()
                }
                .controlSize(.small)
                .padding(.top, 4)
            }
            .padding(20)

            if !vm.blockers.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text("Najpierw zamknij: \(vm.blockers.compactMap(\.localizedName).joined(separator: ", ")). Czyszczenie otwartego programu może się nie udać albo uszkodzić jego dane.")
                        .font(.callout)
                    Spacer()
                    Button("Zamknij te aplikacje") { vm.quitBlockers() }
                }
                .padding(12)
                .glassEffect(.regular.tint(.orange.opacity(0.25)), in: .rect(cornerRadius: 16, style: .continuous))
                .padding(.horizontal, 16)
            }

            List {
                ForEach($vm.results) { $r in
                    if !r.items.isEmpty { CategoryRow(result: $r, selectable: true, onIgnore: { vm.ignore($0) }) }
                }
            }
            .listStyle(.inset(alternatesRowBackgrounds: false))

            Divider()
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Do wyczyszczenia: \(Text("\(vm.selectedCount) pozycji · \(Fmt.bytes(vm.selectedSize))").bold())")
                    Text(String(localized: "Trwale: \(vm.selectedPermanent.count) (cache, logi – odtworzą się same) · do Kosza: \(vm.selectedToTrash.count) (można przywrócić)")
                         + (vm.selectedRisky.isEmpty ? "" : String(localized: " · do weryfikacji: \(vm.selectedRisky.count)")))
                        .font(.caption).foregroundStyle(vm.selectedRisky.isEmpty ? Color.secondary : Color.orange)
                }
                Spacer()
                Button("Anuluj") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Wyczyść zaznaczone") { if vm.selectedRisky.isEmpty { vm.clean() } else { confirmRisky = true } }
                    .buttonStyle(.glassProminent).keyboardShortcut(.defaultAction)
                    .disabled(!vm.anySelected || !vm.blockers.isEmpty)
            }
            .padding(16)
        }
        .onReceive(tick) { _ in vm.objectWillChange.send() }
        .alert("Na pewno usunąć pozycje do weryfikacji?", isPresented: $confirmRisky) {
            Button("Usuń także je", role: .destructive) { vm.clean() }
            Button("Pomiń je, wyczyść resztę") { vm.deselectRisky(); if vm.anySelected { vm.clean() } }
            Button("Wróć do listy", role: .cancel) {}
        } message: {
            let r = vm.selectedRisky
            Text(r.prefix(6).map { String(localized: "• \($0.name) (\(Fmt.bytes($0.size)))\n   \($0.risk ?? "")") }.joined(separator: "\n")
                 + (r.count > 6 ? String(localized: "\n…i \(r.count - 6) więcej") : "")
                 + String(localized: "\n\nSprawdź każdą z nich – jeśli masz wątpliwości, wybierz „Pomiń je”."))
        }
        .frame(minWidth: 760, idealWidth: 820, minHeight: 560, idealHeight: 640)
    }
}

struct CategoryRow: View {
    @Binding var result: CategoryResult
    var selectable: Bool
    var onIgnore: ((URL) -> Void)? = nil

    var body: some View {
        DisclosureGroup(isExpanded: $result.expanded) {
            ForEach($result.items) { $it in
                HStack(spacing: 10) {
                    if selectable {
                        Toggle("", isOn: $it.selected).labelsHidden().toggleStyle(.checkbox)
                    }
                    Image(nsImage: Icons.of(it.url.path))
                        .resizable().frame(width: 18, height: 18)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(it.name).lineLimit(1).truncationMode(.middle)
                        Text(it.note ?? it.url.path.replacingOccurrences(of: FS.home.path, with: "~"))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        if let r = it.risk { RiskLabel(text: r) }
                    }
                    Spacer()
                    if selectable {
                        Text(it.mode == .trash ? "do Kosza" : (it.mode == .sqlite ? "z bazy" : (it.mode == .parts ? "języki" : "trwale")))
                            .font(.caption2.weight(.medium)).foregroundStyle(it.mode == .trash ? Color.green : Color.secondary)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Capsule().fill((it.mode == .trash ? Color.green : Color.secondary).opacity(0.12)))
                    }
                    Text(it.mode == .emptyTrashViaFinder ? "?" : Fmt.bytes(it.size))
                        .monospacedDigit().foregroundStyle(.secondary)
                }
                .padding(.vertical, 1)
                .opacity(selectable && !it.selected ? 0.5 : 1)
                .contextMenu {
                    Button("Pokaż w Finderze") { FS.reveal([it.url]) }
                    if let onIgnore, it.mode != .emptyTrashViaFinder {
                        Button("Zawsze pomijaj") { onIgnore(it.url) }
                    }
                }
            }
        } label: {
            HStack(spacing: 12) {
                if selectable {
                    Toggle("", isOn: Binding(
                        get: { result.allSelected },
                        set: { v in for i in result.items.indices where !v || result.items[i].risk == nil { result.items[i].selected = v } }
                    ))
                    .labelsHidden().toggleStyle(.checkbox)
                }
                IconTile(symbol: result.def.icon, tint: result.def.tint)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(result.def.title).font(.headline)
                        if result.riskyCount > 0 {
                            Text("\(result.riskyCount) do weryfikacji")
                                .font(.caption2.weight(.semibold)).foregroundStyle(.orange)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Capsule().fill(Color.orange.opacity(0.14)))
                        }
                    }
                    Text(result.blocked ? String(localized: "Wymaga Pełnego dostępu do dysku (Ustawienia systemowe → Prywatność).") : result.def.detail)
                        .font(.caption).foregroundStyle(result.blocked ? .orange : .secondary).lineLimit(2)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text(result.items.isEmpty ? (result.blocked ? "—" : "czysto") : Fmt.bytes(result.totalSize))
                        .font(.title3.weight(.semibold)).monospacedDigit()
                        .foregroundStyle(result.items.isEmpty ? .secondary : .primary)
                    if selectable && result.selectedSize != result.totalSize {
                        Text(result.anySelected ? String(localized: "zostanie usunięte \(Fmt.bytes(result.selectedSize))") : String(localized: "zostawiasz wszystko"))
                            .font(.caption).foregroundStyle(.secondary)
                    } else if !selectable && !result.items.isEmpty {
                        Text("\(result.items.count) poz.").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.vertical, 6)
        }
    }
}

/// Ostrzeżenie przy pozycji, która może być ważna.
struct RiskLabel: View {
    let text: String
    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(.caption).foregroundStyle(.orange).lineLimit(2)
            .labelStyle(.titleAndIcon)
    }
}
