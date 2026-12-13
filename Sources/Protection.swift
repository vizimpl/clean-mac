import SwiftUI
import AppKit

/// „Ochrona”: stan zabezpieczeń macOS + skaner śladów adware i porywaczy przeglądarek (wzorce, nie sygnatury).
struct SecurityStatus {
    var sip: Bool?
    var gatekeeper: Bool?
    var fileVault: Bool?
    var firewall: Bool?
    var autoSecurityUpdates: Bool?
    var xprotectVersion: String?
    var xprotectDate: Date?

    static func read() -> SecurityStatus {
        var s = SecurityStatus()
        s.sip = Shell.run("/usr/bin/csrutil", ["status"], timeout: 10).out.contains("enabled") ? true : nil
        if s.sip == nil, Shell.run("/usr/bin/csrutil", ["status"], timeout: 10).out.contains("disabled") { s.sip = false }
        let gk = Shell.run("/usr/sbin/spctl", ["--status"], timeout: 10).out
        s.gatekeeper = gk.contains("enabled") ? true : gk.contains("disabled") ? false : nil
        let fv = Shell.run("/usr/bin/fdesetup", ["status"], timeout: 10).out
        s.fileVault = fv.contains("is On") ? true : fv.contains("is Off") ? false : nil
        let fw = Shell.run("/usr/libexec/ApplicationFirewall/socketfilterfw", ["--getglobalstate"], timeout: 10).out
        s.firewall = fw.contains("enabled") ? true : fw.contains("disabled") ? false : nil
        let su = UserDefaults(suiteName: "/Library/Preferences/com.apple.SoftwareUpdate")
        let critical = su?.object(forKey: "CriticalUpdateInstall") as? Bool ?? true   // brak klucza = domyślnie włączone
        let config = su?.object(forKey: "ConfigDataInstall") as? Bool ?? true
        s.autoSecurityUpdates = critical && config
        let xp = URL(fileURLWithPath: "/Library/Apple/System/Library/CoreServices/XProtect.bundle/Contents/Info.plist")
        s.xprotectVersion = (NSDictionary(contentsOf: xp) as? [String: Any])?["CFBundleShortVersionString"] as? String
        s.xprotectDate = FS.modDate(xp)
        return s
    }
}

struct Finding: Identifiable {
    enum Severity: Int { case high = 0, medium = 1 }
    enum Kind { case agent(StartupItem), file, browserExtension(browser: String), profile }
    let id = UUID()
    let severity: Severity
    let kind: Kind
    let title: String
    let reason: String
    let url: URL?
}

/// Rozszerzenie przeglądarki opartej na Chromium.
struct BrowserExtension: Identifiable {
    let id: String
    let browser: String
    let name: String
    let dir: URL
    let overridesSearch: Bool
}

enum Protection {
    /// Nazwy znane z adware, porywaczy przeglądarek i „optymalizatorów” wątpliwej reputacji.
    static let knownBad = [
        "mackeeper", "advancedmaccleaner", "macautofixer", "genieo", "vsearch", "conduit", "crossrider", "installmac",
        "bundlore", "pirrit", "searchbaron", "searchmine", "maxofferdeal", "mughthesec", "safefinder", "searchmarquis",
        "chumsearch", "weknow", "operatorsearch", "searchpulse", "shlayer", "adload", "macbooster", "smartmacbooster",
        "mactonic", "macmechanic", "macpurifier", "maccleanuppro", "searchrange", "searchwebsvc", "trovi", "mybrowserhelper",
        "geneio", "zeobit", "spinapp", "launchrange", "macsearchtool", "elementarytyped", "browsersafe", "searchprotect",
    ]

    static func matchesKnownBad(_ s: String) -> String? {
        let flat = s.lowercased().filter { $0.isLetter || $0.isNumber }
        return knownBad.first { flat.contains($0) }
    }

    static let suspiciousDirs = ["/Users/Shared/", "/tmp/", "/private/tmp/", "/var/folders/", "/private/var/folders/"]
    static let interpreters = ["/bin/sh", "/bin/bash", "/bin/zsh", "/usr/bin/python3", "/usr/bin/osascript", "/usr/bin/perl", "/usr/bin/curl", "/usr/bin/ruby"]

    static func inHiddenOrTempDir(_ p: String) -> Bool {
        if suspiciousDirs.contains(where: { p.hasPrefix($0) }) { return true }
        return p.split(separator: "/").dropLast().contains { $0.hasPrefix(".") && $0 != ".." && $0 != "." }
    }

    /// Usługi Homebrew (brew services) nie mają podpisu dewelopera – to normalne.
    static func isHomebrew(_ item: StartupItem) -> Bool {
        let p = item.program ?? ""
        return item.label.hasPrefix("homebrew.mxcl.") || item.label.hasPrefix("sh.brew.")
            || p.hasPrefix("/opt/homebrew/") || p.hasPrefix("/usr/local/Cellar/") || p.hasPrefix("/usr/local/opt/")
    }

    static func isMachO(_ u: URL) -> Bool {
        guard let h = try? FileHandle(forReadingFrom: u) else { return false }
        defer { try? h.close() }
        guard let d = try? h.read(upToCount: 4), d.count == 4 else { return false }
        let m = d.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
        return [0xfeedfacf, 0xcffaedfe, 0xcafebabe, 0xbebafeca, 0xfeedface, 0xcefaedfe].contains(m)
    }

    // MARK: Skan

    static func scan(progress: (String) -> Void) -> (findings: [Finding], extensions: [BrowserExtension]) {
        var out: [Finding] = []

        progress(String(localized: "Elementy startowe…"))
        for item in Startup.load() where item.kind != .login && !item.isApple {
            let plistArgs = item.plist.flatMap { NSDictionary(contentsOf: $0) as? [String: Any] }?["ProgramArguments"] as? [String] ?? []
            let all = ([item.program ?? ""] + plistArgs).joined(separator: " ")
            if let bad = matchesKnownBad(item.label + " " + all) {
                out.append(Finding(severity: .high, kind: .agent(item), title: item.name,
                                   reason: String(localized: "Nazwa znana z adware lub niechcianych programów („\(bad)”)."), url: item.plist))
            } else if let p = item.program, inHiddenOrTempDir(p) || plistArgs.dropFirst().contains(where: inHiddenOrTempDir) {
                out.append(Finding(severity: .high, kind: .agent(item), title: item.name,
                                   reason: String(localized: "Uruchamia program z ukrytego lub tymczasowego folderu – typowe dla adware."), url: item.plist))
            } else if let p = item.program, interpreters.contains(p),
                      all.contains("curl ") || all.contains("base64") || all.contains("eval ") {
                out.append(Finding(severity: .high, kind: .agent(item), title: item.name,
                                   reason: String(localized: "Skrypt pobierający lub dekodujący kod przy każdym logowaniu."), url: item.plist))
            } else if item.signed == false && !item.broken && !isHomebrew(item) {
                out.append(Finding(severity: .medium, kind: .agent(item), title: item.name,
                                   reason: String(localized: "Program bez ważnego podpisu dewelopera. Jeśli go nie rozpoznajesz – usuń."), url: item.plist))
            }
        }

        progress(String(localized: "Aplikacje…"))
        for dir in [URL(fileURLWithPath: "/Applications"), FS.h("Applications")] {
            for app in FS.children(dir) where app.pathExtension == "app" {
                if let bad = matchesKnownBad(app.deletingPathExtension().lastPathComponent) {
                    out.append(Finding(severity: .high, kind: .file, title: app.deletingPathExtension().lastPathComponent,
                                       reason: String(localized: "Aplikacja znana jako niechciana („\(bad)”)."), url: app))
                }
            }
        }

        progress(String(localized: "Ukryte programy…"))
        for base in [FS.lib("Application Support"), URL(fileURLWithPath: "/Users/Shared")] {
            for d in FS.children(base) where d.lastPathComponent.hasPrefix(".") && FS.isDir(d) {
                let files = FS.children(d) + FS.children(d).filter(FS.isDir).flatMap(FS.children)
                if files.contains(where: { !FS.isDir($0) && isMachO($0) }) {
                    out.append(Finding(severity: .medium, kind: .file, title: d.lastPathComponent,
                                       reason: String(localized: "Ukryty folder z programem w \(base.path.replacingOccurrences(of: FS.home.path, with: "~")) – tak ukrywa się adware."), url: d))
                }
            }
        }

        progress(String(localized: "Profile konfiguracji…"))
        let prof = Shell.run("/usr/bin/profiles", ["list"], timeout: 15).out
        if !prof.isEmpty && !prof.contains("There are no configuration profiles") && prof.contains("profileIdentifier") {
            let n = prof.components(separatedBy: "profileIdentifier").count - 1
            out.append(Finding(severity: .medium, kind: .profile, title: String(localized: "Profile konfiguracji: \(n)"),
                               reason: String(localized: "Profil może narzucać ustawienia, np. wyszukiwarkę. Firmowe profile są w porządku – sprawdź, czy znasz każdy."), url: nil))
        }

        progress(String(localized: "Rozszerzenia przeglądarek…"))
        let exts = browserExtensions()
        for e in exts {
            if let bad = matchesKnownBad(e.name) {
                out.append(Finding(severity: .high, kind: .browserExtension(browser: e.browser), title: "\(e.name) (\(e.browser))",
                                   reason: String(localized: "Rozszerzenie znane z adware („\(bad)”)."), url: e.dir))
            } else if e.overridesSearch {
                out.append(Finding(severity: .medium, kind: .browserExtension(browser: e.browser), title: "\(e.name) (\(e.browser))",
                                   reason: String(localized: "Zmienia wyszukiwarkę lub stronę startową – typowe dla porywaczy przeglądarek. W porządku, jeśli sam je zainstalowałeś."), url: e.dir))
            }
        }
        return (out.sorted { ($0.severity.rawValue, $0.title) < ($1.severity.rawValue, $1.title) }, exts)
    }

    static let chromium: [(String, String)] = [
        ("Google Chrome", "Google/Chrome"), ("Microsoft Edge", "Microsoft Edge"), ("Brave", "BraveSoftware/Brave-Browser"),
        ("Chromium", "Chromium"), ("Vivaldi", "Vivaldi"), ("Opera", "com.operasoftware.Opera"), ("Arc", "Arc/User Data"),
    ]

    static func browserExtensions() -> [BrowserExtension] {
        var out: [BrowserExtension] = []
        for (browser, rel) in chromium {
            let root = FS.lib("Application Support/" + rel)
            let profiles = FS.children(root).filter { $0.lastPathComponent == "Default" || $0.lastPathComponent.hasPrefix("Profile ") }
                + (FS.isDir(root.appendingPathComponent("Extensions")) ? [root] : [])
            for prof in profiles {
                for ext in FS.children(prof.appendingPathComponent("Extensions")) where FS.isDir(ext) {
                    guard let ver = FS.children(ext).filter(FS.isDir).sorted(by: { $0.lastPathComponent > $1.lastPathComponent }).first,
                          let data = try? Data(contentsOf: ver.appendingPathComponent("manifest.json")),
                          let m = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                    var name = m["name"] as? String ?? ext.lastPathComponent
                    if name.hasPrefix("__MSG_") { name = localizedName(name, manifest: m, dir: ver) ?? ext.lastPathComponent }
                    // wbudowane komponenty przeglądarki pomijamy
                    if ["Chrome Web Store Payments", "Web Store", "Chrome PDF Viewer"].contains(name) { continue }
                    out.append(BrowserExtension(id: "\(browser)/\(prof.lastPathComponent)/\(ext.lastPathComponent)", browser: browser,
                                                name: name, dir: ext, overridesSearch: m["chrome_settings_overrides"] != nil))
                }
            }
        }
        return out.sorted { ($0.browser, $0.name.lowercased()) < ($1.browser, $1.name.lowercased()) }
    }

    private static func localizedName(_ msg: String, manifest: [String: Any], dir: URL) -> String? {
        let key = String(msg.dropFirst(6).dropLast(2)).lowercased()
        var locales = ["en", "en_US"]
        if let d = manifest["default_locale"] as? String { locales.insert(d, at: 0) }
        for l in locales {
            guard let data = try? Data(contentsOf: dir.appendingPathComponent("_locales/\(l)/messages.json")),
                  let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            for (k, v) in j where k.lowercased() == key {
                if let msg = (v as? [String: Any])?["message"] as? String { return msg }
            }
        }
        return nil
    }

    /// Usuwa znalezisko: agent – wyłączenie i plik do Kosza; plik/rozszerzenie – do Kosza (w razie potrzeby z hasłem).
    static func remove(_ f: Finding) -> Bool {
        switch f.kind {
        case .agent(let item): return Startup.remove(item)
        case .file, .browserExtension:
            guard let u = f.url, !FS.isProtected(u) else { return false }
            if (try? FS.trash(u)) != nil { return true }
            return Shell.adminRemove([u])
        case .profile:
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Profiles-Settings.extension")!)
            return false
        }
    }
}

@MainActor
final class ProtectionVM: ObservableObject {
    @Published var status: SecurityStatus?
    @Published var findings: [Finding] = []
    @Published var extensions: [BrowserExtension] = []
    @Published var scanning = false
    @Published var scanned = false
    @Published var stage = ""
    @Published var message: String?

    func loadStatus() {
        Task.detached(priority: .userInitiated) {
            let s = SecurityStatus.read()
            await MainActor.run { self.status = s }
        }
    }

    func scan() {
        scanning = true; message = nil
        Task.detached(priority: .userInitiated) {
            let r = Protection.scan { s in Task { @MainActor in self.stage = s } }
            await MainActor.run {
                self.findings = r.findings; self.extensions = r.extensions
                self.scanning = false; self.scanned = true
            }
        }
    }

    func remove(_ f: Finding) {
        if case .profile = f.kind { _ = Protection.remove(f); return }
        message = Protection.remove(f) ? String(localized: "Usunięto: \(f.title).") : String(localized: "Nie udało się usunąć: \(f.title).")
        scan()
    }
}

struct ProtectionView: View {
    @ObservedObject var vm: ProtectionVM
    @Local private var toRemove: Finding?
    @Local private var showAllExtensions = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                PaneHeader(title: String(localized: "Ochrona"),
                           subtitle: String(localized: "Stan zabezpieczeń macOS i szukanie śladów adware, podejrzanych agentów i porywaczy przeglądarek.")) {
                    if vm.scanning {
                        ProgressView().controlSize(.small)
                        Text(vm.stage).font(.caption).foregroundStyle(.secondary)
                    } else {
                        Button { vm.scan() } label: { Label("Skanuj", systemImage: "checkmark.shield") }
                            .buttonStyle(.glassProminent).controlSize(.large)
                    }
                }
                .padding(.horizontal, -24)

                if !FS.hasFullDiskAccess { FDABanner().padding(.horizontal, -36) }

                statusCard
                if vm.scanned { findingsCard }
                if !vm.extensions.isEmpty { extensionsCard }

                Text("To nie jest antywirus: program szuka typowych śladów adware według wzorców. Przed znanym złośliwym oprogramowaniem chroni wbudowany w macOS XProtect – dbaj, by aktualizacje zabezpieczeń były włączone.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 24).padding(.bottom, 24)
        }
        .scrollContentBackground(.hidden)
        .onAppear { if vm.status == nil { vm.loadStatus() } }
        .alert(String(localized: "Usunąć „\(toRemove?.title ?? "")”?"), isPresented: Binding(get: { toRemove != nil }, set: { if !$0 { toRemove = nil } })) {
            Button("Usuń", role: .destructive) { if let f = toRemove { vm.remove(f) }; toRemove = nil }
            Button("Anuluj", role: .cancel) { toRemove = nil }
        } message: { Text(removeText) }
    }

    var removeText: String {
        guard let f = toRemove else { return "" }
        switch f.kind {
        case .agent: return String(localized: "Element startowy zostanie wyłączony, a jego plik trafi do Kosza (elementy systemowe – po podaniu hasła).")
        case .browserExtension: return String(localized: "Zamknij najpierw przeglądarkę. Folder rozszerzenia trafi do Kosza. Jeśli rozszerzenie wróci (synchronizacja konta), usuń je w ustawieniach przeglądarki.")
        default: return String(localized: "Plik trafi do Kosza – można go z niego przywrócić.")
        }
    }

    func statusRow(_ title: LocalizedStringKey, _ on: Bool?, good: Bool = true, detail: LocalizedStringKey? = nil) -> some View {
        let ok = on.map { $0 == good }
        return HStack(spacing: 10) {
            Image(systemName: ok == nil ? "questionmark.circle" : ok! ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(ok == nil ? .secondary : ok! ? Color.green : Color.orange)
            Text(title)
            Spacer()
            if let detail { Text(detail).foregroundStyle(.secondary) }
            Text(on == nil ? "nieznany" : on! ? "włączone" : "wyłączone").foregroundStyle(.secondary)
        }
    }

    var statusCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                Text("Zabezpieczenia macOS").font(.headline)
                if let s = vm.status {
                    statusRow("Ochrona integralności systemu (SIP)", s.sip)
                    statusRow("Gatekeeper (sprawdzanie aplikacji)", s.gatekeeper)
                    statusRow("FileVault (szyfrowanie dysku)", s.fileVault)
                    statusRow("Zapora sieciowa", s.firewall)
                    statusRow("Automatyczne aktualizacje zabezpieczeń", s.autoSecurityUpdates)
                    HStack(spacing: 10) {
                        Image(systemName: "shield.lefthalf.filled").foregroundStyle(.blue)
                        Text("XProtect (wbudowany antywirus)")
                        Spacer()
                        Text("wersja \(s.xprotectVersion ?? "?") · \(Fmt.date(s.xprotectDate))").foregroundStyle(.secondary)
                    }
                    if s.firewall == false || s.fileVault == false {
                        HStack {
                            Text("Zaporę i FileVault włączysz w Ustawieniach systemowych → Sieć / Prywatność i ochrona.")
                                .font(.callout).foregroundStyle(.secondary)
                            Spacer()
                            Button("Otwórz ustawienia") {
                                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension")!)
                            }
                        }
                    }
                } else {
                    ProgressView().controlSize(.small)
                }
            }
        }
    }

    var findingsCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Wynik skanu").font(.headline)
                    Spacer()
                    if let m = vm.message { Text(m).font(.callout).foregroundStyle(.secondary) }
                }
                if vm.findings.isEmpty {
                    Label("Nie znaleziono śladów adware ani podejrzanych elementów.", systemImage: "checkmark.seal.fill")
                        .foregroundStyle(.green)
                }
                ForEach(vm.findings) { f in
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: f.severity == .high ? "exclamationmark.octagon.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(f.severity == .high ? .red : .orange).font(.title3)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(f.title).font(.body.weight(.semibold))
                                Text(f.severity == .high ? "podejrzane" : "do sprawdzenia")
                                    .font(.caption2.bold()).padding(.horizontal, 6).padding(.vertical, 1)
                                    .background((f.severity == .high ? Color.red : .orange).opacity(0.2), in: Capsule())
                                    .foregroundStyle(f.severity == .high ? .red : .orange)
                            }
                            Text(f.reason).font(.callout).foregroundStyle(.secondary)
                            if let u = f.url {
                                Text(u.path.replacingOccurrences(of: FS.home.path, with: "~")).font(.caption).foregroundStyle(.tertiary)
                                    .lineLimit(1).truncationMode(.middle)
                            }
                        }
                        Spacer()
                        if let u = f.url { Button("Pokaż w Finderze") { FS.reveal([u]) }.controlSize(.small) }
                        if case .profile = f.kind {
                            Button("Otwórz ustawienia") { vm.remove(f) }.controlSize(.small)
                        } else {
                            Button("Usuń…", role: .destructive) { toRemove = f }.controlSize(.small)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }

    var extensionsCard: some View {
        Card {
            DisclosureGroup(isExpanded: $showAllExtensions) {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(vm.extensions) { e in
                        HStack {
                            Text(e.name).lineLimit(1)
                            if e.overridesSearch {
                                Image(systemName: "magnifyingglass.circle").foregroundStyle(.orange)
                                    .help(String(localized: "Zmienia wyszukiwarkę lub stronę startową"))
                            }
                            Spacer()
                            Text(e.browser).foregroundStyle(.secondary)
                            Button { FS.reveal([e.dir]) } label: { Image(systemName: "magnifyingglass") }.buttonStyle(.borderless)
                        }
                        .font(.callout)
                    }
                }
                .padding(.top, 8)
            } label: {
                Text("Wszystkie rozszerzenia przeglądarek (\(vm.extensions.count))").font(.headline)
            }
        }
    }
}
