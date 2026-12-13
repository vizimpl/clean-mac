import SwiftUI
import AppKit

struct StartupItem: Identifiable {
    enum Kind: String {
        case login = "Logowanie", userAgent = "Agent użytkownika", agent = "Agent globalny", daemon = "Usługa systemowa"
        var title: String {
            switch self {
            case .login: String(localized: "Logowanie")
            case .userAgent: String(localized: "Agent użytkownika")
            case .agent: String(localized: "Agent globalny")
            case .daemon: String(localized: "Usługa systemowa")
            }
        }
    }
    let id = UUID()
    let kind: Kind
    let label: String
    let plist: URL?
    let program: String?
    var enabled: Bool
    var name: String
    /// nil = nie sprawdzono / brak programu, false = niepodpisany lub podpis nieważny
    var signed: Bool? = nil
    var signer: String? = nil
    var broken: Bool { if let p = program, p.hasPrefix("/") { return !FS.exists(URL(fileURLWithPath: p)) } else { return false } }
    var isApple: Bool { label.hasPrefix("com.apple.") }
}

enum Startup {
    static func disabled(_ domain: String) -> Set<String> {
        let out = Shell.run("/bin/launchctl", ["print-disabled", domain], timeout: 15).out
        var s = Set<String>()
        for line in out.split(separator: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            // "label" => disabled   (starsze)  /  "label" => true (nowsze)
            guard t.hasPrefix("\""), let end = t.dropFirst().firstIndex(of: "\"") else { continue }
            let label = String(t[t.index(after: t.startIndex)..<end])
            if t.hasSuffix("disabled") || t.hasSuffix("true") { s.insert(label) }
        }
        return s
    }

    /// Weryfikacja podpisu: (czy ważny, kto podpisał).
    static func signature(_ path: String) -> (Bool, String?) {
        let v = Shell.run("/usr/bin/codesign", ["--verify", "--strict", path], timeout: 60)
        let d = Shell.run("/usr/bin/codesign", ["-dv", "--verbose=2", path], timeout: 30).out
        var who: String?
        for line in d.split(separator: "\n") where line.hasPrefix("Authority=") || line.hasPrefix("TeamIdentifier=") {
            if line.hasPrefix("Authority=") && who == nil { who = String(line.dropFirst("Authority=".count)) }
        }
        if who == nil && d.contains("Signature=adhoc") { who = String(localized: "podpis ad-hoc (bez dewelopera)") }
        return (v.status == 0 && !d.contains("Signature=adhoc"), who)
    }

    static func ownerName(_ program: String?) -> String? {
        guard let p = program, let r = p.range(of: ".app/") else { return nil }
        let app = String(p[..<r.lowerBound]) + ".app"
        return FS.fm.displayName(atPath: app).replacingOccurrences(of: ".app", with: "")
    }

    static func load() -> [StartupItem] {
        var items: [StartupItem] = []
        let uid = getuid()
        let userDisabled = disabled("gui/\(uid)")
        let sysDisabled = disabled("system")
        let dirs: [(URL, StartupItem.Kind)] = [
            (FS.lib("LaunchAgents"), .userAgent),
            (URL(fileURLWithPath: "/Library/LaunchAgents"), .agent),
            (URL(fileURLWithPath: "/Library/LaunchDaemons"), .daemon),
        ]
        for (dir, kind) in dirs {
            for f in FS.children(dir) where f.pathExtension == "plist" {
                guard let d = NSDictionary(contentsOf: f) as? [String: Any] else { continue }
                let label = d["Label"] as? String ?? f.deletingPathExtension().lastPathComponent
                let program = (d["Program"] as? String) ?? (d["ProgramArguments"] as? [String])?.first
                let dis = (kind == .daemon ? sysDisabled : userDisabled).contains(label) || (d["Disabled"] as? Bool == true)
                items.append(StartupItem(kind: kind, label: label, plist: f, program: program, enabled: !dis,
                                         name: ownerName(program) ?? label))
            }
        }
        // elementy logowania (System Events)
        let script = """
        set out to ""
        tell application "System Events"
            repeat with i in every login item
                set out to out & (name of i) & tab & (path of i) & linefeed
            end repeat
        end tell
        return out
        """
        let r = Shell.run("/usr/bin/osascript", ["-e", script])
        if r.status == 0 {
            for line in r.out.split(separator: "\n") {
                let p = line.split(separator: "\t", maxSplits: 1).map(String.init)
                guard let name = p.first, !name.isEmpty else { continue }
                items.append(StartupItem(kind: .login, label: name, plist: nil, program: p.count > 1 ? p[1] : nil,
                                         enabled: true, name: name))
            }
        }
        // podpis kodu programów (sygnał ostrzegawczy przy złośliwym oprogramowaniu)
        let programs = items.map(\.program)
        var sigs = [(Bool, String?)?](repeating: nil, count: items.count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: items.count) { i in
            guard let p = programs[i], p.hasPrefix("/"), FS.exists(URL(fileURLWithPath: p)) else { return }
            let r = signature(p)
            lock.lock(); sigs[i] = r; lock.unlock()
        }
        for i in items.indices {
            if let (ok, who) = sigs[i] { items[i].signed = ok; items[i].signer = who }
        }
        return items.sorted { ($0.kind.rawValue, $0.name.lowercased()) < ($1.kind.rawValue, $1.name.lowercased()) }
    }

    /// Włącz/wyłącz. Usługi systemowe wymagają hasła administratora.
    static func setEnabled(_ item: StartupItem, _ on: Bool) -> Bool {
        let uid = getuid()
        switch item.kind {
        case .userAgent, .agent:
            let target = "gui/\(uid)/\(item.label)"
            if on {
                Shell.run("/bin/launchctl", ["enable", target])
                if let p = item.plist { Shell.run("/bin/launchctl", ["bootstrap", "gui/\(uid)", p.path]) }
            } else {
                Shell.run("/bin/launchctl", ["disable", target])
                Shell.run("/bin/launchctl", ["bootout", target])
            }
            return true
        case .daemon:
            let l = Shell.shQuote("system/" + item.label)
            let cmd = on
                ? "/bin/launchctl enable \(l); /bin/launchctl bootstrap system \(Shell.shQuote(item.plist?.path ?? "")) 2>/dev/null; true"
                : "/bin/launchctl disable \(l); /bin/launchctl bootout \(l) 2>/dev/null; true"
            return Shell.appleScript("do shell script \(Shell.asString(cmd)) with administrator privileges")
        case .login:
            return on ? false : remove(item)
        }
    }

    static func remove(_ item: StartupItem) -> Bool {
        switch item.kind {
        case .login:
            return Shell.appleScript("tell application \"System Events\" to delete login item \(Shell.asString(item.label))")
        case .userAgent:
            _ = setEnabled(item, false)
            guard let p = item.plist else { return false }
            return (try? FS.trash(p)) != nil
        case .agent, .daemon:
            _ = setEnabled(item, false)
            guard let p = item.plist else { return false }
            return Shell.adminRemove([p])
        }
    }
}

@MainActor
final class StartupVM: ObservableObject {
    @Published var items: [StartupItem] = []
    @Published var loading = false
    @Published var showApple = false
    @Published var message: String?

    func load() {
        loading = true
        Task.detached(priority: .userInitiated) {
            let i = Startup.load()
            await MainActor.run { self.items = i; self.loading = false }
        }
    }

    func toggle(_ item: StartupItem) {
        if Startup.setEnabled(item, !item.enabled) {
            message = item.enabled ? String(localized: "\(item.name): wyłączono.") : String(localized: "\(item.name): włączono.")
        } else {
            message = String(localized: "Nie udało się zmienić: \(item.name).")
        }
        load()
    }

    func remove(_ item: StartupItem) {
        message = Startup.remove(item) ? String(localized: "Usunięto: \(item.name).") : String(localized: "Nie udało się usunąć: \(item.name).")
        load()
    }
}

struct StartupView: View {
    @ObservedObject var vm: StartupVM
    @Local private var toRemove: StartupItem?

    var shown: [StartupItem] { vm.items.filter { vm.showApple || !$0.isApple } }

    var body: some View {
        VStack(spacing: 0) {
            PaneHeader(title: String(localized: "Elementy startowe"), subtitle: String(localized: "Programy uruchamiane przy logowaniu i usługi działające w tle. Wyłącz to, czego nie potrzebujesz – Mac uruchomi się szybciej.")) {
                Button { vm.load() } label: { Label("Odśwież", systemImage: "arrow.clockwise") }.controlSize(.large)
            }
            HStack {
                Toggle("Pokaż elementy Apple", isOn: $vm.showApple)
                Spacer()
                let unsigned = shown.filter { $0.signed == false && !$0.broken }.count
                if unsigned > 0 {
                    Label("\(unsigned) bez ważnego podpisu", systemImage: "exclamationmark.shield.fill").foregroundStyle(.red)
                }
                let broken = shown.filter(\.broken).count
                if broken > 0 {
                    Label("\(broken) uszkodzonych – program już nie istnieje, można je usunąć", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
            }
            .padding(.horizontal, 20).padding(.bottom, 8)

            List {
                ForEach([StartupItem.Kind.login, .userAgent, .agent, .daemon], id: \.self) { kind in
                    let group = shown.filter { $0.kind == kind }
                    if !group.isEmpty {
                        Section(sectionTitle(kind)) {
                            ForEach(group) { item in row(item) }
                        }
                    }
                }
            }
            .overlay { if vm.loading && vm.items.isEmpty { ProgressView() } }

            Divider()
            HStack {
                Text(vm.message ?? String(localized: "Usługi systemowe (/Library/LaunchDaemons) wymagają hasła administratora.")).foregroundStyle(.secondary)
                Spacer()
            }
            .padding(14)
        }
        .onAppear { if vm.items.isEmpty { vm.load() } }
        .alert("Usunąć „\(toRemove?.name ?? "")” z elementów startowych?", isPresented: Binding(get: { toRemove != nil }, set: { if !$0 { toRemove = nil } })) {
            Button("Usuń", role: .destructive) { if let i = toRemove { vm.remove(i) }; toRemove = nil }
            Button("Anuluj", role: .cancel) { toRemove = nil }
        } message: {
            Text(toRemove?.kind == .login ? "Program nie będzie uruchamiany przy logowaniu (sam program zostaje)."
                 : "Plik konfiguracji usługi zostanie usunięty. Jeśli należy do zainstalowanej aplikacji, może ona przestać działać poprawnie – bezpieczniej jest ją tylko wyłączyć.")
        }
    }

    func sectionTitle(_ k: StartupItem.Kind) -> String {
        switch k {
        case .login: String(localized: "Uruchamiane przy logowaniu")
        case .userAgent: String(localized: "Agenci użytkownika (~/Library/LaunchAgents)")
        case .agent: String(localized: "Agenci dla wszystkich użytkowników (/Library/LaunchAgents)")
        case .daemon: String(localized: "Usługi systemowe (/Library/LaunchDaemons)")
        }
    }

    func row(_ item: StartupItem) -> some View {
        HStack(spacing: 10) {
            if let p = item.program, let r = p.range(of: ".app") {
                Image(nsImage: Icons.of(String(p[..<r.upperBound]))).resizable().frame(width: 24, height: 24)
            } else {
                Image(systemName: "gearshape.2").frame(width: 24, height: 24).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(item.name).lineLimit(1)
                    if item.signed == false && !item.broken {
                        Text("NIEPODPISANY").font(.caption2.bold()).foregroundStyle(.white)
                            .padding(.horizontal, 5).padding(.vertical, 1).background(Capsule().fill(.red))
                            .help("Program nie ma ważnego podpisu dewelopera. Jeśli go nie rozpoznajesz – sprawdź, to typowy znak złośliwego oprogramowania.")
                    }
                    if item.broken {
                        Text("USZKODZONY").font(.caption2.bold()).foregroundStyle(.white)
                            .padding(.horizontal, 5).padding(.vertical, 1).background(Capsule().fill(.orange))
                    }
                }
                Text((item.kind == .login ? (item.program ?? "") : String(localized: "\(item.label) · \(item.program ?? "—")"))
                     + (item.signer.map { " · \($0)" } ?? ""))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            if item.kind != .login {
                Toggle("", isOn: Binding(get: { item.enabled }, set: { _ in vm.toggle(item) }))
                    .toggleStyle(.switch).labelsHidden().controlSize(.small)
                    .help(item.enabled ? String(localized: "Wyłącz") : String(localized: "Włącz"))
            }
            Button { toRemove = item } label: { Image(systemName: "trash") }.buttonStyle(.borderless)
                .help("Usuń z elementów startowych")
        }
        .contextMenu {
            if let p = item.plist { Button("Pokaż plik konfiguracji") { FS.reveal([p]) } }
            if let p = item.program, p.hasPrefix("/"), FS.exists(URL(fileURLWithPath: p)) {
                Button("Pokaż program") { FS.reveal([URL(fileURLWithPath: p)]) }
            }
        }
    }
}
