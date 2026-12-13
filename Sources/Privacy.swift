import SwiftUI
import AppKit

enum PrivacyClean {
    /// Pozycja z kilku plików (np. History + History-journal); nil, gdy żaden nie istnieje.
    static func group(_ name: String, _ urls: [URL], on: Bool, mode: CleanMode = .permanent, note: String? = nil) -> CleanItem? {
        let existing = urls.filter { FS.exists($0) }
        guard let first = existing.first else { return nil }
        let size = existing.reduce(Int64(0)) { $0 + FS.size(of: $1) }
        var it = CleanItem(url: first, name: name, size: size, selected: on, mode: mode, note: note, extra: Array(existing.dropFirst()))
        it.risk = risk(for: urls)
        return it
    }

    /// Pozycje, których usunięcie ma odczuwalne skutki – wymagają potwierdzenia.
    /// Rozpoznawane po nazwach plików (niezależnie od języka interfejsu).
    static func risk(for urls: [URL]) -> String? {
        let names = urls.map { $0.lastPathComponent.lowercased() }
        if names.contains(where: { $0.contains("cookies") }) { return String(localized: "Zostaniesz wylogowany ze wszystkich stron w tej przeglądarce.") }
        if names.contains(where: { $0.contains("session") || $0.contains("tabs") }) { return String(localized: "Stracisz otwarte i ostatnio zamknięte karty.") }
        if names.contains(where: { $0.hasSuffix("_history") }) { return String(localized: "Stracisz historię wpisywanych poleceń.") }
        return nil
    }

    static func cacheItem(_ name: String, _ dirs: [URL]) -> CleanItem? {
        let existing = dirs.filter { FS.isDir($0) }
        guard let first = existing.first else { return nil }
        let size = existing.reduce(Int64(0)) { $0 + FS.size(of: $1) }
        guard size > 0 else { return nil }
        return CleanItem(url: first, name: name, size: size, selected: true, mode: .contents, extra: Array(existing.dropFirst()))
    }

    /// Przeglądarki oparte na Chromium – profile „Default”, „Profile N”.
    static func chromium(id: String, title: String, base: URL, cache: URL, bundle: String, tint: Color, singleProfile: Bool = false) -> CategoryDef {
        CategoryDef(id: id, title: title,
                    detail: String(localized: "Historia i pamięć podręczna zaznaczone; ciasteczka (wylogują Cię ze stron) i sesje – do wyboru. Hasła i zakładki nie są ruszane."),
                    icon: "globe", tint: tint, defaultOn: true, needsFDA: false, appPrefix: bundle, hideWhenEmpty: true) {
            guard FS.isDir(base) else { return [] }
            var profiles: [(URL, String)] = []
            if singleProfile {
                profiles = [(base, "")]
            } else {
                var names: [String: String] = [:]
                if let data = try? Data(contentsOf: base.appendingPathComponent("Local State")),
                   let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let cache = (json["profile"] as? [String: Any])?["info_cache"] as? [String: Any] {
                    for (k, v) in cache { names[k] = (v as? [String: Any])?["name"] as? String }
                }
                profiles = FS.children(base)
                    .filter { $0.lastPathComponent == "Default" || $0.lastPathComponent.hasPrefix("Profile ") }
                    .map { ($0, " – " + (names[$0.lastPathComponent] ?? $0.lastPathComponent)) }
            }
            var out: [CleanItem] = []
            for (p, label) in profiles {
                let f = { (n: String) in p.appendingPathComponent(n) }
                if let i = group(String(localized: "Historia przeglądania\(label)"),
                                 ["History", "History-journal", "Visited Links", "Top Sites", "Top Sites-journal", "Shortcuts",
                                  "Shortcuts-journal", "Network Action Predictor", "Network Action Predictor-journal"].map(f), on: true) { out.append(i) }
                if let i = group(String(localized: "Ciasteczka\(label)"), ["Cookies", "Cookies-journal", "Network/Cookies", "Network/Cookies-journal"].map(f),
                                 on: false, note: String(localized: "Wylogowuje ze wszystkich stron")) { out.append(i) }
                if let i = group(String(localized: "Sesje i ostatnie karty\(label)"), ["Sessions", "Current Session", "Last Session", "Current Tabs", "Last Tabs"].map(f),
                                 on: false) { out.append(i) }
                let cacheDir = singleProfile ? cache : cache.appendingPathComponent(p.lastPathComponent)
                if let i = cacheItem(String(localized: "Pamięć podręczna\(label)"),
                                     [cacheDir, f("Code Cache"), f("GPUCache"), f("Service Worker/CacheStorage")]) { out.append(i) }
            }
            return out
        }
    }

    static let categories: [CategoryDef] = [
        CategoryDef(id: "safari", title: "Safari",
                    detail: String(localized: "Historia, lista pobranych, pamięć podręczna; ciasteczka do wyboru. Zakładki i hasła nie są ruszane. Historia z iCloud może wrócić z innych urządzeń."),
                    icon: "safari", tint: .blue, defaultOn: true, needsFDA: true, appPrefix: "com.apple.Safari", hideWhenEmpty: true) {
            let s = FS.lib("Safari")
            let c = FS.lib("Containers/com.apple.Safari/Data/Library")
            return [
                group(String(localized: "Historia przeglądania"), ["History.db", "History.db-wal", "History.db-shm", "History.db-lock"].map { s.appendingPathComponent($0) }, on: true),
                group(String(localized: "Lista pobranych plików"), [s.appendingPathComponent("Downloads.plist")], on: true),
                group(String(localized: "Ostatnia sesja (karty)"), [s.appendingPathComponent("LastSession.plist")], on: false),
                group(String(localized: "Ciasteczka"), [c.appendingPathComponent("Cookies/Cookies.binarycookies"), FS.lib("Cookies/Cookies.binarycookies")],
                      on: false, note: String(localized: "Wylogowuje ze wszystkich stron")),
                cacheItem(String(localized: "Pamięć podręczna"), [c.appendingPathComponent("Caches"), FS.lib("Caches/com.apple.Safari")]),
            ].compactMap { $0 }
        },
        chromium(id: "chrome", title: String(localized: "Google Chrome"), base: FS.lib("Application Support/Google/Chrome"),
                 cache: FS.lib("Caches/Google/Chrome"), bundle: "com.google.Chrome", tint: .green),
        chromium(id: "edge", title: String(localized: "Microsoft Edge"), base: FS.lib("Application Support/Microsoft Edge"),
                 cache: FS.lib("Caches/Microsoft Edge"), bundle: "com.microsoft.edgemac", tint: .teal),
        chromium(id: "brave", title: "Brave", base: FS.lib("Application Support/BraveSoftware/Brave-Browser"),
                 cache: FS.lib("Caches/BraveSoftware/Brave-Browser"), bundle: "com.brave.Browser", tint: .orange),
        chromium(id: "arc", title: "Arc", base: FS.lib("Application Support/Arc/User Data"),
                 cache: FS.lib("Caches/Arc/User Data"), bundle: "company.thebrowser.Browser", tint: .indigo),
        chromium(id: "vivaldi", title: "Vivaldi", base: FS.lib("Application Support/Vivaldi"),
                 cache: FS.lib("Caches/Vivaldi"), bundle: "com.vivaldi.Vivaldi", tint: .red),
        chromium(id: "opera", title: "Opera", base: FS.lib("Application Support/com.operasoftware.Opera"),
                 cache: FS.lib("Caches/com.operasoftware.Opera"), bundle: "com.operasoftware.Opera", tint: .red, singleProfile: true),
        CategoryDef(id: "firefox", title: "Firefox",
                    detail: String(localized: "Historia (zakładki zostają), pamięć podręczna; ciasteczka, sesje i historia formularzy do wyboru."),
                    icon: "flame", tint: .orange, defaultOn: true, needsFDA: false, appPrefix: "org.mozilla.firefox", hideWhenEmpty: true) {
            var out: [CleanItem] = []
            for p in FS.children(FS.lib("Application Support/Firefox/Profiles")) where FS.isDir(p) {
                let label = " – " + p.lastPathComponent
                let places = p.appendingPathComponent("places.sqlite")
                if FS.exists(places) {
                    out.append(CleanItem(url: places, name: String(localized: "Historia przeglądania\(label)"), size: FS.size(of: places), selected: true,
                                         mode: .sqlite, note: String(localized: "Usuwa odwiedziny – zakładki zostają"),
                                         sql: "DELETE FROM moz_historyvisits; DELETE FROM moz_inputhistory"))
                }
                if let i = group(String(localized: "Ciasteczka\(label)"), ["cookies.sqlite", "cookies.sqlite-wal"].map { p.appendingPathComponent($0) },
                                 on: false, note: String(localized: "Wylogowuje ze wszystkich stron")) { out.append(i) }
                if let i = group(String(localized: "Historia formularzy\(label)"), ["formhistory.sqlite"].map { p.appendingPathComponent($0) }, on: false) { out.append(i) }
                if let i = group(String(localized: "Sesje\(label)"), ["sessionstore.jsonlz4", "sessionstore-backups"].map { p.appendingPathComponent($0) }, on: false) { out.append(i) }
                if let i = cacheItem(String(localized: "Pamięć podręczna\(label)"), [FS.lib("Caches/Firefox/Profiles").appendingPathComponent(p.lastPathComponent)]) { out.append(i) }
            }
            return out
        },
        CategoryDef(id: "traces", title: String(localized: "Ślady w systemie"),
                    detail: String(localized: "Listy ostatnio używanych dokumentów, aplikacji i serwerów. Historia Terminala – do wyboru."),
                    icon: "eye.slash.fill", tint: .gray, defaultOn: true, needsFDA: false) {
            var out: [CleanItem] = []
            let sfl = FS.lib("Application Support/com.apple.sharedfilelist")
            for f in FS.children(sfl) where f.lastPathComponent.contains("Recent") {
                out.append(CleanItem(url: f, name: String(localized: "Ostatnie: ") + f.deletingPathExtension().lastPathComponent
                    .replacingOccurrences(of: "com.apple.LSSharedFileList.", with: ""), size: FS.size(of: f), selected: true, mode: .permanent))
            }
            for f in FS.children(sfl.appendingPathComponent("com.apple.LSSharedFileList.ApplicationRecentDocuments")) {
                out.append(CleanItem(url: f, name: String(localized: "Ostatnie dokumenty aplikacji: ") + f.deletingPathExtension().lastPathComponent,
                                     size: FS.size(of: f), selected: true, mode: .permanent))
            }
            if let i = group(String(localized: "Historia Terminala (zsh/bash)"), [FS.h(".zsh_history"), FS.h(".bash_history"), FS.h(".zsh_sessions")], on: false) {
                out.append(i)
            }
            return out
        },
    ]
}

struct PrivacyView: View {
    @ObservedObject var vm: CleanupVM
    var body: some View {
        CleanupView(vm: vm, title: String(localized: "Prywatność"),
                    subtitle: String(localized: "Historia, ciasteczka i pamięć podręczna przeglądarek oraz ślady ostatnio używanych plików."),
                    info: String(localized: "Przeglądarki muszą być zamknięte podczas czyszczenia – aplikacja przypomni o tym przed usunięciem."))
    }
}
