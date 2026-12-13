import Foundation

/// Nieużywane tłumaczenia aplikacji (*.lproj).
/// Bezpieczne dla podpisu: macOS oznacza zawartość folderów .lproj w podpisie jako „optional”,
/// więc usunięcie całego folderu językowego nie unieważnia podpisu (sprawdzone `codesign --verify --strict`).
/// Pomijamy aplikacje Apple, aplikacje bez prawa zapisu (instalowane jako root) i nigdy nie ruszamy
/// języków z ustawień systemu, angielskiego ani „Base”.
enum Languages {
    static let appManagementURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AppBundles")!

    /// Czy macOS pozwala temu programowi zmieniać inne aplikacje (Prywatność › Zarządzanie aplikacjami).
    /// Sprawdzane na pierwszej aplikacji (nie Apple), której właścicielem jest użytkownik.
    private static let permLock = NSLock()
    nonisolated(unsafe) private static var permCache: (value: Bool, at: Date)?

    static var canModifyApps: Bool {
        permLock.lock(); defer { permLock.unlock() }
        if let c = permCache, Date().timeIntervalSince(c.at) < 10 { return c.value }
        let v = checkModifyApps()
        permCache = (v, Date())
        return v
    }

    private static func checkModifyApps() -> Bool {
        for a in appFolders where !(Bundle(url: a)?.bundleIdentifier ?? "com.apple.").hasPrefix("com.apple.") {
            let c = a.appendingPathComponent("Contents").path
            var st = stat()
            guard lstat(c, &st) == 0, st.st_uid == getuid() else { continue }
            return access(c, W_OK) == 0
        }
        return true
    }

    /// stare nazwy folderów (English.lproj) → kod języka
    static let legacy: [String: String] = [
        "english": "en", "polish": "pl", "german": "de", "french": "fr", "japanese": "ja", "spanish": "es",
        "italian": "it", "dutch": "nl", "portuguese": "pt", "russian": "ru", "chinese": "zh", "korean": "ko",
        "swedish": "sv", "danish": "da", "finnish": "fi", "norwegian": "no", "czech": "cs", "ukrainian": "uk",
    ]

    /// kody języków, które zostają (języki z Ustawień systemowych + angielski)
    static var kept: Set<String> {
        var s: Set<String> = ["en", "base"]
        // języki z Ustawień systemowych (nie język interfejsu tej aplikacji)
        for l in AppLanguage.systemLanguages { s.insert(code(l)) }
        if let l = Locale.current.language.languageCode?.identifier { s.insert(l.lowercased()) }
        return s
    }

    static func code(_ name: String) -> String {
        let n = name.lowercased()
        if let l = legacy[n] { return l }
        return String(n.split(whereSeparator: { $0 == "-" || $0 == "_" }).first ?? Substring(n))
    }

    static var appFolders: [URL] {
        let roots = [URL(fileURLWithPath: "/Applications"), FS.h("Applications")]
        var apps: [URL] = []
        for r in roots {
            for u in FS.children(r) where !FS.isSymlink(u) {
                if u.pathExtension == "app" { apps.append(u) }
                else if FS.isDir(u) { apps += FS.children(u).filter { $0.pathExtension == "app" && !FS.isSymlink($0) } }
            }
        }
        return apps
    }

    /// Pieczęć podpisu jednego pakietu: które foldery .lproj są w całości „optional”
    /// (ich usunięcie nie unieważnia podpisu). Klucz = ścieżka względem katalogu z _CodeSignature.
    static func lprojSeal(sealRoot: URL) -> [String: Bool]? {
        let f = sealRoot.appendingPathComponent("_CodeSignature/CodeResources")
        guard let d = NSDictionary(contentsOf: f), let files = (d["files2"] ?? d["files"]) as? [String: Any] else { return nil }
        var all: [String: Bool] = [:]
        for (k, v) in files {
            guard let r = k.range(of: ".lproj/") else { continue }
            let dir = String(k[..<r.lowerBound]) + ".lproj"
            let opt = ((v as? [String: Any])?["optional"] as? Bool) == true
            all[dir] = (all[dir] ?? true) && opt
        }
        return all
    }

    /// Foldery .lproj do usunięcia w danej aplikacji (bez wchodzenia do ich środka).
    /// Tylko te, które podpis pakietu oznacza jako opcjonalne – inaczej podpis (np. frameworka Chrome) przestałby być ważny.
    static func unused(in app: URL, keep: Set<String>) -> [URL] {
        var out: [URL] = []
        var seals: [String: [String: Bool]?] = [:]
        let appPath = app.standardizedFileURL.path
        let appSigned = FS.exists(app.appendingPathComponent("Contents/_CodeSignature/CodeResources"))
        guard let en = FileManager.default.enumerator(at: app, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                                                      options: [], errorHandler: { _, _ in true }) else { return [] }
        for case let u as URL in en {
            guard u.pathExtension == "lproj" else { continue }
            en.skipDescendants()
            if FS.isSymlink(u) { continue }
            let c = code(u.deletingPathExtension().lastPathComponent)
            if keep.contains(c) { continue }
            // pomijamy aplikacje instalowane jako root (EACCES); EPERM = brak zgody „Zarządzanie aplikacjami”
            if access(u.deletingLastPathComponent().path, W_OK) != 0 && errno == EACCES { continue }
            // każda pieczęć (pakiet, framework, aplikacja nadrzędna) obejmująca ten folder musi go mieć jako „optional”
            let path = u.standardizedFileURL.path
            var root = u.deletingLastPathComponent()
            var ok = true, sealed = false
            while ok && root.standardizedFileURL.path.count >= appPath.count {
                if FS.exists(root.appendingPathComponent("_CodeSignature/CodeResources")) {
                    let key = root.standardizedFileURL.path
                    if seals[key] == nil { seals[key] = lprojSeal(sealRoot: root) }
                    guard let seal = seals[key] ?? nil else { ok = false; break }   // nieczytelna pieczęć – nie ryzykujemy
                    sealed = true
                    if let allOptional = seal[String(path.dropFirst(key.count + 1))], !allOptional { ok = false }
                }
                root = root.deletingLastPathComponent()
            }
            if ok && (sealed || !appSigned) { out.append(u) }
        }
        return out
    }

    /// Test (CLI): usuwa języki z KOPII aplikacji wg tych samych reguł – do sprawdzenia podpisu.
    static func stripCopy(_ app: URL) -> Int {
        let dirs = unused(in: app, keep: kept)
        for d in dirs { try? FileManager.default.removeItem(at: d) }
        return dirs.count
    }

    static func scan() -> [CleanItem] {
        let keep = kept
        let apps = appFolders.filter { a in
            let id = Bundle(url: a)?.bundleIdentifier ?? ""
            return !id.hasPrefix("com.apple.") && !id.isEmpty && a.path != Bundle.main.bundlePath
        }
        var out: [CleanItem] = []
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: apps.count) { i in
            let a = apps[i]
            let dirs = unused(in: a, keep: keep)
            guard !dirs.isEmpty else { return }
            let size = dirs.reduce(Int64(0)) { $0 + FS.size(of: $1) }
            guard size >= 1_000_000 else { return }
            let blocked = access(dirs[0].deletingLastPathComponent().path, W_OK) != 0
            let langs = Set(dirs.map { code($0.deletingPathExtension().lastPathComponent) }).sorted()
            let shown = langs.prefix(8).joined(separator: ", ") + (langs.count > 8 ? "…" : "")
            let item = CleanItem(url: a, name: FileManager.default.displayName(atPath: a.path).replacingOccurrences(of: ".app", with: ""),
                                 size: size, selected: true, mode: .parts,
                                 note: String(localized: "\(langs.count) jęz.: \(shown)") + (blocked ? String(localized: " · wymaga zgody „Zarządzanie aplikacjami”") : ""),
                                 extra: dirs)
            lock.lock(); out.append(item); lock.unlock()
        }
        return out.sorted { $0.size > $1.size }
    }
}
