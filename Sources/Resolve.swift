import SwiftUI
import AppKit

/// DaVinci Resolve – lokalizacje czytane z jego własnej konfiguracji, a nie zgadywane.
enum Resolve {
    static let bundlePrefix = "com.blackmagic-design.DaVinciResolve"
    static let support = FS.lib("Application Support/Blackmagic Design/DaVinci Resolve")
    static let prefs = FS.lib("Preferences/Blackmagic Design/DaVinci Resolve")

    static var appURL: URL? {
        if let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundlePrefix) { return u }
        for p in ["/Applications/DaVinci Resolve/DaVinci Resolve.app", "/Applications/DaVinci Resolve Studio/DaVinci Resolve.app",
                  "/Applications/DaVinci Resolve.app"] where FS.exists(URL(fileURLWithPath: p)) {
            return URL(fileURLWithPath: p)
        }
        return nil
    }

    static var installed: Bool { appURL != nil || FS.isDir(support) }
    /// sprawdzone raz przy starcie – używane w widokach (bez odpytywania Launch Services przy każdym odświeżeniu)
    static let installedAtLaunch = installed

    static var isRunning: Bool {
        NSWorkspace.shared.runningApplications.contains { ($0.bundleIdentifier ?? "").hasPrefix(bundlePrefix) }
    }

    /// config.dat – linie „klucz = wartość”
    static func config() -> [String: String] {
        guard let data = try? Data(contentsOf: prefs.appendingPathComponent("config.dat")) else { return [:] }
        let text = String(decoding: data, as: UTF8.self)
        var out: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2 && !parts[0].hasPrefix("//") { out[parts[0]] = parts[1] }
        }
        return out
    }

    /// wartość znacznika z config.user.xml
    static func userXML(_ tag: String) -> String? {
        guard let xml = try? String(contentsOf: prefs.appendingPathComponent("config.user.xml"), encoding: .utf8),
              let r = xml.range(of: "<\(tag)>([^<]*)</\(tag)>", options: .regularExpression) else { return nil }
        let v = xml[r].replacingOccurrences(of: "<\(tag)>", with: "").replacingOccurrences(of: "</\(tag)>", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return v.isEmpty ? nil : v
    }

    /// Lokalizacje magazynu mediów (Media Storage) – tam Resolve tworzy CacheClip.
    static func mediaRoots(_ cfg: [String: String]) -> [URL] {
        var roots: [URL] = []
        for (k, v) in cfg where k.range(of: #"^Site\.\d+\.FS\.\d+\.Root$"#, options: .regularExpression) != nil {
            if v == "/Volumes" {
                for vol in FS.children(URL(fileURLWithPath: "/Volumes")) where !FS.isSymlink(vol) { roots.append(vol) }
            } else {
                roots.append(URL(fileURLWithPath: v))
            }
        }
        if roots.isEmpty { roots = [FS.h("Movies")] }
        return roots.filter { FS.isDir($0) }
    }

    static func cacheDirs(_ cfg: [String: String]) -> [URL] {
        let name = cfg["RenderCaching.CacheDir"] ?? "CacheClip"
        if name.hasPrefix("/") { return FS.isDir(URL(fileURLWithPath: name)) ? [URL(fileURLWithPath: name)] : [] }
        var dirs = mediaRoots(cfg).map { $0.appendingPathComponent(name) }.filter { FS.isDir($0) }
        let def = FS.h("Movies").appendingPathComponent(name)
        if FS.isDir(def) && !dirs.contains(def) { dirs.append(def) }
        return dirs
    }

    static var backupDir: URL {
        if let p = userXML("ProjectBackupLocation") { return URL(fileURLWithPath: p) }
        return FS.h("Movies/Resolve Project Backups")
    }

    /// UUID projektu → nazwa (z plików Info.txt w CacheClip).
    static func projectNames(_ cfg: [String: String]) -> [String: String] {
        var map: [String: String] = [:]
        for dir in cacheDirs(cfg) {
            for p in FS.children(dir) {
                guard let txt = try? String(contentsOf: p.appendingPathComponent("Info.txt"), encoding: .utf8) else { continue }
                for line in txt.split(whereSeparator: \.isNewline) where line.hasPrefix("Project Name:") {
                    map[p.lastPathComponent] = line.dropFirst("Project Name:".count).trimmingCharacters(in: .whitespaces)
                }
            }
        }
        return map
    }

    static let stampF: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyyMMddHHmmss"; return f
    }()
    static let showF: DateFormatter = {
        let f = DateFormatter(); f.locale = AppLanguage.locale; f.setLocalizedDateFormatFromTemplate("dMMMyyyyHHmm"); return f
    }()

    // MARK: Skany

    static func renderCache(on: Bool = true) -> [CleanItem] {
        let cfg = config()
        let names = projectNames(cfg)
        var out: [CleanItem] = []
        for dir in cacheDirs(cfg) {
            for p in FS.children(dir) where FS.isDir(p) && !["OptimizedMedia", "ProxyMedia", "Proxy"].contains(p.lastPathComponent) {
                let s = FS.size(of: p)
                guard s >= 100_000 else { continue }   // sam Info.txt – pusty cache
                let name = names[p.lastPathComponent] ?? String(localized: "Projekt \(p.lastPathComponent.prefix(8))…")
                out.append(CleanItem(url: p, name: String(localized: "Cache renderowania: \(name)"), size: s, selected: on, mode: .permanent,
                                     note: String(localized: "Ostatnio użyty: \(Fmt.date(FS.modDate(p))) · \(dir.path.replacingOccurrences(of: FS.home.path, with: "~"))")))
            }
        }
        return out
    }

    static func generatedMedia() -> [CleanItem] {
        let cfg = config()
        var candidates: [URL] = []
        for base in cacheDirs(cfg) + mediaRoots(cfg) {
            for name in ["OptimizedMedia", "ProxyMedia", "Proxy"] {
                candidates.append(base.appendingPathComponent(name))
            }
        }
        for (k, v) in cfg where k.localizedCaseInsensitiveContains("proxy") && v.hasPrefix("/") { candidates.append(URL(fileURLWithPath: v)) }
        var seen = Set<String>()
        return candidates.compactMap { u -> CleanItem? in
            guard FS.isDir(u), seen.insert(u.standardizedFileURL.path).inserted else { return nil }
            let s = FS.size(of: u)
            guard s > 0 else { return nil }
            let kind = u.lastPathComponent == "OptimizedMedia" ? String(localized: "Zoptymalizowane media") : String(localized: "Media proxy")
            return CleanItem(url: u, name: kind, size: s, selected: false, mode: .contents,
                             note: u.path.replacingOccurrences(of: FS.home.path, with: "~") + String(localized: " · Resolve wygeneruje je ponownie w razie potrzeby"))
        }
    }

    /// Kopie projektów: zostaw `keep` najnowszych na każdą oś czasu; starsze niż `olderDays` są zaznaczone.
    static func oldBackups(keep: Int = 2, olderDays: Int = 30) -> [CleanItem] {
        let cfg = config()
        let names = projectNames(cfg)
        let cutoff = Date().addingTimeInterval(-Double(olderDays) * 86_400)
        var out: [CleanItem] = []
        for proj in FS.children(backupDir) where FS.isDir(proj) {
            let pname = names[proj.lastPathComponent] ?? String(localized: "Projekt \(proj.lastPathComponent.prefix(8))…")
            for timeline in FS.children(proj) where FS.isDir(timeline) {
                let files = FS.children(timeline).filter { !$0.lastPathComponent.hasPrefix(".") }
                    .map { f -> (URL, Date) in
                        let stamp = f.pathExtension
                        return (f, stampF.date(from: stamp) ?? FS.modDate(f) ?? .distantPast)
                    }
                    .sorted { $0.1 > $1.1 }
                for (f, d) in files.dropFirst(keep) {
                    out.append(CleanItem(url: f, name: String(localized: "\(pname) – kopia z \(showF.string(from: d))"), size: FS.size(of: f),
                                         selected: d < cutoff, mode: .trash,
                                         note: String(localized: "Zostaje \(min(keep, files.count)) najnowszych kopii tej osi czasu")))
                }
            }
        }
        return out
    }

    static func logs() -> [CleanItem] {
        var out: [CleanItem] = []
        let logs = support.appendingPathComponent("logs")
        if FS.isDir(logs) {
            let s = FS.size(of: logs)
            if s > 0 { out.append(CleanItem(url: logs, name: String(localized: "Logi Resolve"), size: s, selected: true, mode: .contents)) }
        }
        let crash = support.appendingPathComponent("crash_archive.txt")
        if FS.exists(crash) {
            out.append(CleanItem(url: crash, name: String(localized: "Archiwum awarii"), size: FS.size(of: crash), selected: true, mode: .permanent))
        }
        for r in FS.children(FS.lib("Logs/DiagnosticReports")) where r.lastPathComponent.localizedCaseInsensitiveContains("resolve") {
            out.append(CleanItem(url: r, name: String(localized: "Raport awarii: \(r.lastPathComponent)"), size: FS.size(of: r), selected: true, mode: .permanent))
        }
        return out
    }

    static func otherCaches() -> [CleanItem] {
        let cfg = config()
        var out: [CleanItem] = []
        if let p = cfg["System.FrameIO.CacheDir"], FS.isDir(URL(fileURLWithPath: p)) {
            let u = URL(fileURLWithPath: p)
            let s = FS.size(of: u)
            if s > 0 { out.append(CleanItem(url: u, name: String(localized: "Cache Frame.io"), size: s, selected: true, mode: .contents)) }
        }
        for c in FS.children(FS.lib("Caches")) where c.lastPathComponent.hasPrefix("com.blackmagic-design") {
            let s = FS.size(of: c)
            if s > 0 { out.append(CleanItem(url: c, name: c.lastPathComponent, size: s, selected: true, mode: .contents)) }
        }
        return out
    }

    static var databaseSize: Int64 { FS.size(of: support.appendingPathComponent("Resolve Project Library")) }
}

enum ResolveClean {
    /// Kategoria do głównego „Sprzątania” – tylko bezpieczne rzeczy.
    static let smart = CategoryDef(
        id: "resolve", title: String(localized: "DaVinci Resolve"),
        detail: String(localized: "Cache renderowania, logi i cache Frame.io. Kopie projektów i media proxy – w zakładce DaVinci Resolve."),
        icon: "film.stack", tint: .pink, defaultOn: true, needsFDA: false,
        appPrefix: Resolve.bundlePrefix, hideWhenEmpty: true
    ) {
        guard Resolve.installed else { return [] }
        return Resolve.renderCache() + Resolve.logs() + Resolve.otherCaches()
    }

    static let categories: [CategoryDef] = [
        CategoryDef(id: "rv-cache", title: String(localized: "Cache renderowania (CacheClip)"),
                    detail: String(localized: "Pliki Render Cache i Smart Cache dla każdego projektu. Resolve wyrenderuje je ponownie przy odtwarzaniu."),
                    icon: "square.stack.3d.down.forward.fill", tint: .pink, defaultOn: true, needsFDA: false,
                    appPrefix: Resolve.bundlePrefix) { Resolve.renderCache() },
        CategoryDef(id: "rv-backups", title: String(localized: "Stare kopie zapasowe projektów"),
                    detail: String(localized: "Automatyczne kopie osi czasu. Zawsze zostają 2 najnowsze dla każdej osi; zaznaczone są kopie starsze niż 30 dni. Trafią do Kosza."),
                    icon: "clock.arrow.circlepath", tint: .orange, defaultOn: true, needsFDA: false,
                    appPrefix: Resolve.bundlePrefix) { Resolve.oldBackups() },
        CategoryDef(id: "rv-media", title: String(localized: "Zoptymalizowane media i proxy"),
                    detail: String(localized: "Pliki pośrednie do płynnej edycji. Duże, ale Resolve może je wygenerować ponownie – domyślnie odznaczone."),
                    icon: "film", tint: .purple, defaultOn: false, needsFDA: false,
                    appPrefix: Resolve.bundlePrefix) { Resolve.generatedMedia() },
        CategoryDef(id: "rv-logs", title: String(localized: "Logi i raporty awarii"),
                    detail: String(localized: "Dzienniki Resolve i raporty po awariach."),
                    icon: "doc.text.fill", tint: .gray, defaultOn: true, needsFDA: false,
                    appPrefix: Resolve.bundlePrefix) { Resolve.logs() },
        CategoryDef(id: "rv-other", title: String(localized: "Inne pliki tymczasowe"),
                    detail: String(localized: "Cache Frame.io i pamięć podręczna Blackmagic Design."),
                    icon: "archivebox.fill", tint: .blue, defaultOn: true, needsFDA: false,
                    appPrefix: Resolve.bundlePrefix) { Resolve.otherCaches() },
    ]
}

struct ResolveView: View {
    @ObservedObject var vm: CleanupVM
    @Local private var dbSize: Int64?

    var body: some View {
        if Resolve.installedAtLaunch {
            CleanupView(vm: vm, title: String(localized: "DaVinci Resolve"),
                        subtitle: String(localized: "Cache renderowania, stare kopie projektów, proxy i logi. Ścieżki są odczytywane z ustawień Resolve."),
                        info: infoText)
                .onAppear {
                    if dbSize == nil {
                        DispatchQueue.global().async {
                            let s = Resolve.databaseSize
                            DispatchQueue.main.async { dbSize = s }
                        }
                    }
                }
        } else {
            VStack(spacing: 10) {
                Image(systemName: "film.stack").font(.system(size: 48)).foregroundStyle(.secondary)
                Text("Nie wykryto DaVinci Resolve").font(.title2.bold())
                Text("Ta zakładka zadziała po zainstalowaniu Resolve.").foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    var infoText: String {
        var parts: [String] = []
        if Resolve.isRunning { parts.append(String(localized: "Resolve jest uruchomiony – zamknij go przed czyszczeniem.")) }
        parts.append(String(localized: "Bazy projektów\(dbSize.map { " (\(Fmt.bytes($0)))" } ?? "") i galerii stopklatek nie ruszam – zarządzaj nimi w Menedżerze projektów."))
        return parts.joined(separator: " ")
    }
}
