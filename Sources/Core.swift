import Foundation
import AppKit
import Darwin

let kAppName = "Czysty Dysk"

// MARK: - Język interfejsu

enum AppLanguage {
    /// Obsługiwane języki interfejsu (kod → folder .lproj).
    static let supported: [String: String] = ["pl": "pl", "en": "en", "de": "de", "ru": "ru", "fr": "fr", "zh": "zh-Hans"]

    /// Języki z Ustawień systemowych (globalnie, nie z ustawień tej aplikacji).
    static var systemLanguages: [String] {
        (CFPreferencesCopyValue("AppleLanguages" as CFString, kCFPreferencesAnyApplication,
                                kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? [String]) ?? Locale.preferredLanguages
    }

    /// Główny język systemu, jeśli jest obsługiwany – w przeciwnym razie angielski.
    static let chosen: String = {
        // CZYSTYDYSK_LANG – tylko do testów tłumaczeń
        let first = ProcessInfo.processInfo.environment["CZYSTYDYSK_LANG"] ?? systemLanguages.first
        guard let first else { return "en" }
        let code = String(first.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" }).first ?? "en")
        return supported[code] ?? "en"
    }()

    /// Język interfejsu z regionem systemu (formaty dat i liczb).
    static let locale: Locale = {
        let region = Locale.current.region?.identifier ?? ""
        return Locale(identifier: region.isEmpty ? chosen : "\(chosen)_\(region)")
    }()

    /// Wymusza wybrany język dla tego uruchomienia (bez zapisywania w ustawieniach).
    static func apply() {
        var args = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        args["AppleLanguages"] = [chosen]
        UserDefaults.standard.setVolatileDomain(args, forName: UserDefaults.argumentDomain)
    }
}
let kAuthor = "VIZIM"
let kAuthorURL = URL(string: "https://www.vizim.pl")!

// MARK: - Formatowanie

enum Fmt {
    private static let byteF: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.countStyle = .file
        return f
    }()

    static func bytes(_ b: Int64) -> String { byteF.string(fromByteCount: max(0, b)) }

    private static let dateF: DateFormatter = {
        let f = DateFormatter()
        f.locale = AppLanguage.locale
        f.dateStyle = .medium
        f.timeStyle = .none
        return f
    }()

    static func date(_ d: Date?) -> String {
        guard let d else { return "—" }
        return dateF.string(from: d)
    }
}

// MARK: - Tryby usuwania

enum CleanMode: String {
    /// usuń trwale (pamięć podręczna, logi – odtwarzają się same)
    case permanent
    /// usuń zawartość folderu, zostaw sam folder
    case contents
    /// przenieś do Kosza (pliki użytkownika, aplikacje)
    case trash
    /// opróżnij Kosz przez Findera (gdy brak Pełnego dostępu do dysku)
    case emptyTrashViaFinder
    /// wykonaj polecenie SQL na bazie (historia Firefoksa bez zakładek)
    case sqlite
    /// usuń tylko wskazane części (`extra`), np. nieużywane języki w aplikacji – sama aplikacja zostaje
    case parts
}

// MARK: - System plików

enum FS {
    static let fm = FileManager.default
    static let home = FileManager.default.homeDirectoryForCurrentUser

    static func h(_ p: String) -> URL { home.appendingPathComponent(p) }
    static func lib(_ p: String) -> URL { home.appendingPathComponent("Library").appendingPathComponent(p) }

    static func exists(_ u: URL) -> Bool { fm.fileExists(atPath: u.path) }

    static func isDir(_ u: URL) -> Bool {
        var d: ObjCBool = false
        return fm.fileExists(atPath: u.path, isDirectory: &d) && d.boolValue
    }

    static func isSymlink(_ u: URL) -> Bool {
        (try? u.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true
    }

    static func children(_ u: URL) -> [URL] {
        (try? fm.contentsOfDirectory(at: u, includingPropertiesForKeys: nil, options: [])) ?? []
    }

    static func childrenOrNil(_ u: URL) -> [URL]? {
        try? fm.contentsOfDirectory(at: u, includingPropertiesForKeys: nil, options: [])
    }

    /// Miejsce zajmowane przez pojedynczy plik (bloki na dysku, jak w Finderze „na dysku”).
    static func fileSize(_ u: URL) -> Int64 {
        var st = stat()
        guard lstat(u.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return 0 }
        return Int64(st.st_blocks) * 512
    }

    /// Rzeczywiste miejsce zajmowane na dysku przez plik/folder.
    /// fts(3) jest kilkukrotnie szybszy od FileManager.enumerator; twarde dowiązania liczone raz.
    static func size(of u: URL, isCancelled: () -> Bool = { false }) -> Int64 {
        var st = stat()
        guard lstat(u.path, &st) == 0 else { return 0 }
        let type = st.st_mode & S_IFMT
        if type == S_IFLNK { return 0 }
        if type != S_IFDIR { return type == S_IFREG ? Int64(st.st_blocks) * 512 : 0 }

        var total: Int64 = 0
        var seenLinks = Set<UInt64>()
        guard let root = strdup(u.path) else { return 0 }
        defer { free(root) }
        var paths: [UnsafeMutablePointer<CChar>?] = [root, nil]
        guard let fts = fts_open(&paths, FTS_PHYSICAL | FTS_NOCHDIR, nil) else { return 0 }
        defer { fts_close(fts) }
        var n = 0
        while let ent = fts_read(fts) {
            let info = Int32(ent.pointee.fts_info)
            if info == FTS_F, let sp = ent.pointee.fts_statp {
                let s = sp.pointee
                if s.st_nlink > 1 {
                    let key = (UInt64(UInt32(bitPattern: s.st_dev)) << 40) ^ UInt64(s.st_ino)
                    if !seenLinks.insert(key).inserted { continue }
                }
                total += Int64(s.st_blocks) * 512
            }
            n += 1
            if n % 4000 == 0 && isCancelled() { break }
        }
        return total
    }

    static func modDate(_ u: URL) -> Date? {
        (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }

    static func appName(forBundleId id: String) -> String? {
        guard id.split(separator: ".").count >= 2,
              let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return nil }
        return fm.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }

    // MARK: Ochrona przed usunięciem rzeczy krytycznych

    static let protectedExact: Set<String> = {
        let hp = home.path
        var s: Set<String> = ["/", "/System", "/Library", "/Applications", "/Users", "/usr", "/bin", "/sbin",
                              "/private", "/var", "/etc", "/opt", "/Volumes", "/cores", hp]
        for p in ["Library", "Library/Caches", "Library/Logs", "Library/Application Support", "Library/Containers",
                  "Library/Group Containers", "Library/Preferences", "Library/Developer", "Library/Mail",
                  "Library/Mobile Documents", "Library/CloudStorage", "Library/Keychains",
                  "Desktop", "Documents", "Downloads", "Pictures", "Movies", "Music", "Applications", ".Trash"] {
            s.insert(hp + "/" + p)
        }
        return s
    }()

    static func isProtected(_ u: URL) -> Bool {
        let p = u.standardizedFileURL.path
        // ścieżka po rozwiązaniu dowiązań folderów nadrzędnych (np. /etc → /private/etc)
        let real = u.deletingLastPathComponent().resolvingSymlinksInPath().appendingPathComponent(u.lastPathComponent).path
        if real != p && isProtectedPath(real) { return true }
        return isProtectedPath(p)
    }

    private static func isProtectedPath(_ p: String) -> Bool {
        if protectedExact.contains(p) { return true }
        // korzeń dysku zewnętrznego (/Volumes/X)
        if p.hasPrefix("/Volumes/") && p.split(separator: "/").count == 2 { return true }
        for pre in ["/private/etc/", "/etc/", "/private/var/root/", "/Library/Keychains/"] where p.hasPrefix(pre) { return true }
        for pre in ["/System/", "/usr/", "/bin/", "/sbin/", "/private/var/db/", "/Library/Apple/"] where p.hasPrefix(pre) {
            return true
        }
        if p.hasPrefix(lib("Keychains").path) { return true }
        return false
    }

    // MARK: Usuwanie

    @discardableResult
    static func delete(_ u: URL, mode: CleanMode) -> (freed: Int64, ok: Bool) {
        if mode == .emptyTrashViaFinder {
            return (0, Shell.appleScript("tell application \"Finder\" to empty trash"))
        }
        if mode == .contents {
            // folder sam w sobie może być chroniony (np. ~/Library/Logs) – usuwamy tylko jego zawartość
            var freed: Int64 = 0
            for c in children(u) where !isProtected(c) {
                freed += delete(c, mode: .permanent).freed
            }
            return (freed, true)
        }
        if mode == .parts { return (0, true) }   // części usuwa CleanupVM.clean (extra)
        if isProtected(u) { return (0, false) }
        // siatka bezpieczeństwa: pliki użytkownika nigdy nie są kasowane trwale przez sprzątanie – tylko do Kosza
        if mode != .trash && Safety.isUserContent(u) {
            DeleteLog.add(String(localized: "ODMOWA (plik użytkownika, trwale)"), u, 0)
            return (0, false)
        }
        let s = size(of: u)
        switch mode {
        case .trash:
            do { try trash(u); return (s, true) } catch { return (0, false) }
        default:
            do { try fm.removeItem(at: u); DeleteLog.add("trwale", u, s); return (s, true) } catch {
                let rest = exists(u) ? size(of: u) : 0
                return (max(0, s - rest), false)
            }
        }
    }

    /// Przeniesienie do Kosza z wpisem w historii usunięć.
    static func trash(_ u: URL) throws {
        let s = size(of: u)
        try fm.trashItem(at: u, resultingItemURL: nil)
        DeleteLog.add(String(localized: "do Kosza"), u, s)
    }

    /// Trwałe usunięcie wskazane wprost przez użytkownika (np. „Usuń trwale” w Dużych plikach) – z wpisem w historii.
    static func removeConfirmed(_ u: URL) throws {
        guard !isProtected(u) else { throw CocoaError(.fileWriteNoPermission) }
        let s = size(of: u)
        try fm.removeItem(at: u)
        DeleteLog.add(String(localized: "trwale (potwierdzone)"), u, s)
    }

    /// Usuwa pliki starsze niż `cutoff` (wg daty modyfikacji) – dla trybu automatycznego.
    static func deleteOld(_ dir: URL, cutoff: Date) -> Int64 {
        guard !isSymlink(dir), isDir(dir), !Safety.isUserContent(dir) else { return 0 }
        let keys: [URLResourceKey] = [.isRegularFileKey, .contentModificationDateKey, .totalFileAllocatedSizeKey]
        guard let en = fm.enumerator(at: dir, includingPropertiesForKeys: keys, options: [],
                                     errorHandler: { _, _ in true }) else { return 0 }
        var freed: Int64 = 0
        for case let f as URL in en {
            guard let v = try? f.resourceValues(forKeys: Set(keys)), v.isRegularFile == true,
                  let m = v.contentModificationDate, m < cutoff else { continue }
            let s = Int64(v.totalFileAllocatedSize ?? 0)
            if (try? fm.removeItem(at: f)) != nil { freed += s }
        }
        if freed > 0 { DeleteLog.add(String(localized: "auto (pliki starsze niż \(Fmt.date(cutoff)))"), dir, freed) }
        return freed
    }

    static func runSQL(_ db: URL, _ sql: String) -> (freed: Int64, ok: Bool) {
        guard FS.exists(db), !sql.isEmpty else { return (0, false) }
        let before = fileSize(db)
        let r = Shell.run("/usr/bin/sqlite3", [db.path, sql + "; VACUUM;"], timeout: 120)
        return (max(0, before - fileSize(db)), r.status == 0)
    }

    private static let fdaLock = NSLock()
    private static var fdaCache: (value: Bool, at: Date)?

    /// Wynik buforowany na 5 s – widoki pytają o to przy każdym odświeżeniu.
    static var hasFullDiskAccess: Bool {
        fdaLock.lock(); defer { fdaLock.unlock() }
        if let c = fdaCache, Date().timeIntervalSince(c.at) < 5 { return c.value }
        let v = checkFullDiskAccess()
        fdaCache = (v, Date())
        return v
    }

    private static func checkFullDiskAccess() -> Bool {
        let tcc = lib("Application Support/com.apple.TCC/TCC.db")
        if let h = try? FileHandle(forReadingFrom: tcc) { try? h.close(); return true }
        return false
    }

    static func openFullDiskAccessSettings() {
        if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(u)
        }
    }

    static func reveal(_ urls: [URL]) { NSWorkspace.shared.activateFileViewerSelecting(urls) }
}

// MARK: - Ikony (pamięć podręczna – NSWorkspace.icon jest kosztowne przy każdym odświeżeniu listy)

enum Icons {
    private static let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 2000
        return c
    }()

    static func of(_ path: String) -> NSImage {
        if let i = cache.object(forKey: path as NSString) { return i }
        let i = NSWorkspace.shared.icon(forFile: path)
        cache.setObject(i, forKey: path as NSString)
        return i
    }
}

// MARK: - Lista wykluczeń („Zawsze pomijaj”)

enum IgnoreList {
    static let key = "ignoredPaths"
    static var paths: [String] {
        get { UserDefaults.standard.stringArray(forKey: key) ?? [] }
        set { UserDefaults.standard.set(Array(Set(newValue)).sorted(), forKey: key) }
    }
    static func contains(_ u: URL) -> Bool {
        let p = u.standardizedFileURL.path
        return paths.contains { p == $0 || p.hasPrefix($0 + "/") }
    }
    static func add(_ u: URL) { paths = paths + [u.standardizedFileURL.path] }
    static func remove(_ p: String) { paths = paths.filter { $0 != p } }
}

// MARK: - Powłoka / AppleScript

enum Shell {
    @discardableResult
    /// Uruchamia program. `timeout` – po tylu sekundach proces jest przerywany (nil = bez limitu,
    /// np. gdy czekamy na hasło administratora).
    static func run(_ path: String, _ args: [String], timeout: TimeInterval? = nil) -> (status: Int32, out: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        p.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        do { try p.run() } catch { return (-1, "") }
        // czytanie w tle – inaczej duże wyjście zablokuje proces, a limit czasu nie zadziała
        var data = Data()
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async {
            data = pipe.fileHandleForReading.readDataToEndOfFile()
            done.signal()
        }
        if let timeout, done.wait(timeout: .now() + timeout) == .timedOut {
            p.terminate()
            _ = done.wait(timeout: .now() + 2)
            return (-2, "")
        }
        if timeout == nil { done.wait() }
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    @discardableResult
    static func appleScript(_ src: String) -> Bool {
        run("/usr/bin/osascript", ["-e", src]).status == 0
    }

    static func asString(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    static func shQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Przeniesienie do Kosza z uprawnieniami administratora (system zapyta o hasło).
    /// Nigdy nie kasujemy trwale – pliki trafiają do ~/.Trash i można je przywrócić.
    static func adminRemove(_ urls: [URL]) -> Bool {
        let paths = urls.map { $0.standardizedFileURL.path }
            .filter { !FS.isProtected(URL(fileURLWithPath: $0)) && $0.split(separator: "/").count >= 2 }
        guard !paths.isEmpty else { return false }
        let trash = FS.h(".Trash").path
        let stamp = Int(Date().timeIntervalSince1970)
        let cmd = paths.map { p in
            let name = (p as NSString).lastPathComponent
            return "/bin/mv -f \(shQuote(p)) \(shQuote(trash + "/" + name + " (\(stamp))"))"
        }.joined(separator: " && ")
        let ok = appleScript("do shell script \(asString(cmd)) with administrator privileges")
        if ok { for p in paths { DeleteLog.add(String(localized: "do Kosza (administrator)"), URL(fileURLWithPath: p), 0) } }
        return ok
    }

    static func notify(_ title: String, _ text: String) {
        appleScript("display notification \(asString(text)) with title \(asString(title))")
    }
}

// MARK: - Dysk

struct DiskInfo {
    var total: Int64 = 0
    var free: Int64 = 0
    var freeWithPurgeable: Int64 = 0
    var used: Int64 { max(0, total - freeWithPurgeable) }
    var purgeable: Int64 { max(0, freeWithPurgeable - free) }
}

enum Disk {
    private typealias EstimateFn = @convention(c) (CFURL) -> UInt64
    private static let estimateFn: EstimateFn? = {
        guard let h = dlopen("/System/Library/Frameworks/CoreServices.framework/CoreServices", RTLD_NOW),
              let p = dlsym(h, "CSDiskSpaceGetRecoveryEstimate") else { return nil }
        return unsafeBitCast(p, to: EstimateFn.self)
    }()

    /// Szacunek miejsca, które macOS może zwolnić (to samo co „do wyczyszczenia” w Finderze).
    static func recoveryEstimate() -> Int64? {
        guard let f = estimateFn else { return nil }
        return Int64(clamping: f(FS.home as CFURL))
    }

    static func info() -> DiskInfo {
        let keys: Set<URLResourceKey> = [.volumeTotalCapacityKey, .volumeAvailableCapacityKey,
                                         .volumeAvailableCapacityForImportantUsageKey]
        guard let v = try? FS.home.resourceValues(forKeys: keys) else { return DiskInfo() }
        let free = Int64(v.volumeAvailableCapacity ?? 0)
        // purgeable jak w Finderze i MacCleaner Pro: CSDiskSpaceGetRecoveryEstimate (CoreServices),
        // a gdy niedostępne – różnica „ważne użycie” − wolne
        let purgeable = max(recoveryEstimate() ?? 0, Int64(v.volumeAvailableCapacityForImportantUsage ?? 0) - free)
        return DiskInfo(total: Int64(v.volumeTotalCapacity ?? 0),
                        free: free,
                        freeWithPurgeable: free + max(0, purgeable))
    }

    static func localSnapshots() -> [String] {
        Shell.run("/usr/bin/tmutil", ["listlocalsnapshotdates", "/"]).out
            .split(separator: "\n").map(String.init)
            .filter { $0.range(of: #"^\d{4}-\d{2}-\d{2}"#, options: .regularExpression) != nil }
    }

    static func deleteLocalSnapshots() -> Bool {
        Shell.appleScript("do shell script \"/usr/bin/tmutil deletelocalsnapshots /\" with administrator privileges")
    }
}

// MARK: - Statystyki

enum Prefs {
    static var totalFreed: Int64 {
        get { Int64(UserDefaults.standard.double(forKey: "totalFreed")) }
        set { UserDefaults.standard.set(Double(newValue), forKey: "totalFreed") }
    }

    static func int(_ key: String, _ def: Int) -> Int {
        UserDefaults.standard.object(forKey: key) as? Int ?? def
    }

    static func bool(_ key: String, _ def: Bool) -> Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? def
    }
}

final class CancelToken {
    var cancelled = false
}

// MARK: - Automatyczne sprzątanie (LaunchAgent uruchamia binarkę z --auto)

enum AutoClean {
    static func run(ageDays: Int, includeDev: Bool, includeXcode: Bool, includeResolve: Bool = false) -> Int64 {
        let cutoff = Date().addingTimeInterval(-Double(max(0, ageDays)) * 86_400)
        var freed: Int64 = 0
        for c in FS.children(FS.lib("Caches")) where !Categories.cacheExcluded.contains(c.lastPathComponent) && !IgnoreList.contains(c) {
            freed += FS.deleteOld(c, cutoff: cutoff)
        }
        freed += FS.deleteOld(FS.lib("Logs"), cutoff: cutoff)
        if includeDev {
            for (_, u) in Categories.devCaches where FS.exists(u) {
                freed += FS.deleteOld(u, cutoff: cutoff)
            }
        }
        if includeXcode {
            for d in FS.children(FS.lib("Developer/Xcode/DerivedData")) where (FS.modDate(d) ?? Date()) < cutoff {
                freed += FS.delete(d, mode: .permanent).freed
            }
        }
        if includeResolve && Resolve.installed && !Resolve.isRunning {
            for dir in Resolve.cacheDirs(Resolve.config()) {
                for p in FS.children(dir) where FS.isDir(p) && !["OptimizedMedia", "ProxyMedia", "Proxy"].contains(p.lastPathComponent)
                    && (FS.modDate(p) ?? Date()) < cutoff {
                    freed += FS.delete(p, mode: .permanent).freed
                }
            }
            freed += FS.deleteOld(Resolve.support.appendingPathComponent("logs"), cutoff: cutoff)
        }
        return freed
    }

    static func log(_ s: String) {
        let url = FS.lib("Logs/CzystyDysk.log")
        let line = "\(Date()): \(s)\n"
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); try? h.close()
        } else {
            try? line.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    static func runHeadless() {
        let freed = run(ageDays: Prefs.int("autoAgeDays", 7),
                        includeDev: Prefs.bool("autoDev", true),
                        includeXcode: Prefs.bool("autoXcode", true),
                        includeResolve: Prefs.bool("autoResolve", false))
        Prefs.totalFreed += freed
        let info = Disk.info()
        let lowGB = Prefs.int("lowSpaceGB", 20)
        let msg = String(localized: "Zwolniono \(Fmt.bytes(freed)). Wolne miejsce: \(Fmt.bytes(info.freeWithPurgeable)).")
        log(msg)
        if info.freeWithPurgeable < Int64(lowGB) * 1_000_000_000 {
            Shell.notify(String(localized: "\(kAppName) – mało miejsca!"), msg + String(localized: " Otwórz aplikację, by posprzątać więcej."))
        } else if freed > 100_000_000 {
            Shell.notify(kAppName, msg)
        }
    }
}

enum Agent {
    static let label = "pl.vizim.czystydysk.auto"
    static var plistURL: URL { FS.lib("LaunchAgents/\(label).plist") }
    static var isInstalled: Bool { FS.exists(plistURL) }

    @discardableResult
    static func install(weekly: Bool) -> Bool {
        guard let exe = Bundle.main.executablePath else { return false }
        var cal: [String: Int] = ["Hour": 12, "Minute": 0]
        if weekly { cal["Weekday"] = 1 }
        let dict: [String: Any] = [
            "Label": label,
            "ProgramArguments": [exe, "--auto"],
            "StartCalendarInterval": cal,
            "RunAtLoad": false,
            "ProcessType": "Background",
            "LowPriorityIO": true,
            "Nice": 10,
        ]
        do {
            try FS.fm.createDirectory(at: plistURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
            try data.write(to: plistURL)
        } catch { return false }
        let uid = getuid()
        Shell.run("/bin/launchctl", ["bootout", "gui/\(uid)/\(label)"])
        return Shell.run("/bin/launchctl", ["bootstrap", "gui/\(uid)", plistURL.path]).status == 0
    }

    static func uninstall() {
        Shell.run("/bin/launchctl", ["bootout", "gui/\(getuid())/\(label)"])
        try? FS.fm.removeItem(at: plistURL)
    }
}


// MARK: - Bezpieczeństwo

enum Safety {
    /// Foldery z plikami użytkownika – sprzątanie nigdy nie kasuje w nich niczego trwale.
    static var userRoots: [String] {
        ["Desktop", "Documents", "Downloads", "Pictures", "Music", "Library/Mobile Documents", "Library/CloudStorage",
         "Library/Mail", "Library/Messages", "Library/Application Support/MobileSync"].map { FS.h($0).path }
    }

    static func isUserContent(_ u: URL) -> Bool {
        let p = u.standardizedFileURL.path
        if p.contains(".photoslibrary") || p.contains(".fcpbundle") || p.contains(".logicx") { return true }
        return userRoots.contains { p == $0 || p.hasPrefix($0 + "/") }
    }
}

/// Historia wszystkiego, co program usunął: ~/Library/Logs/CzystyDysk-historia.log
enum DeleteLog {
    static let url = FS.lib("Logs/CzystyDysk-historia.log")
    private static let lock = NSLock()
    private static let df: ISO8601DateFormatter = { let f = ISO8601DateFormatter(); f.timeZone = .current; return f }()

    static func add(_ action: String, _ u: URL, _ size: Int64) {
        let line = "\(df.string(from: Date()))\t\(action)\t\(Fmt.bytes(size))\t\(u.path)\n"
        lock.lock(); defer { lock.unlock() }
        // rotacja: powyżej 5 MB poprzednia historia trafia do .1
        if FS.fileSize(url) > 5_000_000 {
            let old = url.deletingPathExtension().appendingPathExtension("1.log")
            try? FileManager.default.removeItem(at: old)
            try? FileManager.default.moveItem(at: url, to: old)
        }
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close()
        } else {
            try? line.write(to: url, atomically: true, encoding: .utf8)
        }
    }
}
