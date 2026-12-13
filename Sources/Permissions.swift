import SwiftUI
import AppKit

/// Uprawnienia aplikacji (baza TCC) i zapamiętane sieci Wi-Fi.
struct TCCEntry: Identifiable, Hashable {
    var id: String { "\(system ? "s" : "u")|\(service)|\(client)" }
    let service: String      // np. kTCCServiceCamera
    let client: String       // identyfikator pakietu albo ścieżka
    let isBundle: Bool
    let allowed: Bool
    let system: Bool         // z bazy systemowej (/Library/…)
    let modified: Date?

    var shortService: String { service.replacingOccurrences(of: "kTCCService", with: "") }

    var serviceName: String {
        switch shortService {
        case "Camera": String(localized: "Kamera")
        case "Microphone": String(localized: "Mikrofon")
        case "ScreenCapture": String(localized: "Nagrywanie ekranu")
        case "Accessibility": String(localized: "Dostępność")
        case "PostEvent": String(localized: "Sterowanie komputerem")
        case "ListenEvent": String(localized: "Monitorowanie klawiatury")
        case "SystemPolicyAllFiles": String(localized: "Pełny dostęp do dysku")
        case "SystemPolicyDesktopFolder": String(localized: "Folder Biurko")
        case "SystemPolicyDocumentsFolder": String(localized: "Folder Dokumenty")
        case "SystemPolicyDownloadsFolder": String(localized: "Folder Pobrane")
        case "SystemPolicyNetworkVolumes": String(localized: "Woluminy sieciowe")
        case "SystemPolicyRemovableVolumes": String(localized: "Dyski wymienne")
        case "SystemPolicyAppBundles", "SystemPolicyAppData": String(localized: "Zarządzanie aplikacjami")
        case "AddressBook": String(localized: "Kontakty")
        case "Calendar": String(localized: "Kalendarze")
        case "Reminders": String(localized: "Przypomnienia")
        case "Photos", "PhotosAdd": String(localized: "Zdjęcia")
        case "AppleEvents": String(localized: "Automatyzacja")
        case "MediaLibrary": String(localized: "Muzyka i multimedia")
        case "SpeechRecognition": String(localized: "Rozpoznawanie mowy")
        case "BluetoothAlways": "Bluetooth"
        case "DeveloperTool": String(localized: "Narzędzia deweloperskie")
        case "FileProviderDomain", "FileProviderPresence": String(localized: "Dostawcy plików")
        default: shortService
        }
    }
}

enum TCC {
    static let userDB = FS.lib("Application Support/com.apple.TCC/TCC.db")
    static let systemDB = URL(fileURLWithPath: "/Library/Application Support/com.apple.TCC/TCC.db")

    /// nil = brak dostępu (potrzebny Pełny dostęp do dysku).
    static func load() -> [TCCEntry]? {
        var out: [TCCEntry] = []
        var any = false
        for (db, system) in [(userDB, false), (systemDB, true)] {
            let r = Shell.run("/usr/bin/sqlite3", ["-readonly", "-separator", "\t", db.path,
                                                   "SELECT service, client, client_type, auth_value, last_modified FROM access"], timeout: 15)
            guard r.status == 0 else { continue }
            any = true
            for line in r.out.split(separator: "\n") {
                let c = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
                guard c.count >= 5 else { continue }
                out.append(TCCEntry(service: c[0], client: c[1], isBundle: c[2] == "0", allowed: c[3] == "2",
                                    system: system, modified: Double(c[4]).map { Date(timeIntervalSince1970: $0) }))
            }
        }
        return any ? out : nil
    }

    /// Cofnięcie zgody – aplikacja zapyta ponownie przy następnym użyciu.
    static func reset(_ e: TCCEntry) -> Bool {
        guard e.isBundle else { return false }
        if Shell.run("/usr/bin/tccutil", ["reset", e.shortService, e.client], timeout: 15).status == 0,
           !(load() ?? []).contains(where: { $0.id == e.id }) { return true }
        // wpisy z bazy systemowej wymagają administratora
        let cmd = "/usr/bin/tccutil reset \(Shell.shQuote(e.shortService)) \(Shell.shQuote(e.client))"
        return Shell.appleScript("do shell script \(Shell.asString(cmd)) with administrator privileges")
    }
}

enum WiFi {
    static var interface: String? {
        let out = Shell.run("/usr/sbin/networksetup", ["-listallhardwareports"], timeout: 10).out
        let lines = out.split(separator: "\n").map(String.init)
        for (i, l) in lines.enumerated() where l.contains("Wi-Fi") || l.contains("AirPort") {
            if i + 1 < lines.count, lines[i + 1].hasPrefix("Device: ") { return String(lines[i + 1].dropFirst(8)) }
        }
        return nil
    }

    static func preferred(_ iface: String) -> [String] {
        Shell.run("/usr/sbin/networksetup", ["-listpreferredwirelessnetworks", iface], timeout: 10).out
            .split(separator: "\n").dropFirst().map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    static func remove(_ ssids: [String], iface: String) -> Bool {
        guard !ssids.isEmpty else { return true }
        let cmd = ssids.map { "/usr/sbin/networksetup -removepreferredwirelessnetwork \(Shell.shQuote(iface)) \(Shell.shQuote($0))" }
            .joined(separator: "; ")
        return Shell.appleScript("do shell script \(Shell.asString(cmd)) with administrator privileges")
    }
}

@MainActor
final class PermissionsVM: ObservableObject {
    @Published var entries: [TCCEntry]? = nil
    @Published var loaded = false
    @Published var showDenied = false
    @Published var wifiIface: String?
    @Published var networks: [String] = []
    @Published var selectedNetworks: Set<String> = []
    @Published var message: String?
    private var names: [String: String] = [:]

    func load() {
        Task.detached(priority: .userInitiated) {
            let e = TCC.load()
            let iface = WiFi.interface
            let nets = iface.map(WiFi.preferred) ?? []
            await MainActor.run {
                self.entries = e; self.loaded = true
                self.wifiIface = iface; self.networks = nets
                self.selectedNetworks = self.selectedNetworks.intersection(nets)
            }
        }
    }

    func appName(_ client: String) -> String {
        if let n = names[client] { return n }
        var n = client
        if client.hasPrefix("/") {
            n = (client as NSString).lastPathComponent
        } else if let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: client) {
            n = FS.fm.displayName(atPath: u.path).replacingOccurrences(of: ".app", with: "")
        }
        names[client] = n
        return n
    }

    func appIcon(_ client: String) -> NSImage? {
        if client.hasPrefix("/") { return Icons.of(client) }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: client).map { Icons.of($0.path) }
    }

    /// Aplikacje (bez składników Apple) z ich uprawnieniami.
    var byApp: [(client: String, items: [TCCEntry])] {
        let list = (entries ?? []).filter { (showDenied || $0.allowed) && !$0.client.hasPrefix("com.apple.") && !$0.client.hasPrefix("/System/") && !$0.client.hasPrefix("/usr/") }
        return Dictionary(grouping: list, by: \.client)
            .map { ($0.key, $0.value.sorted { $0.serviceName < $1.serviceName }) }
            .sorted { appName($0.client).lowercased() < appName($1.client).lowercased() }
    }

    func reset(_ items: [TCCEntry], label: String) {
        let ok = items.filter(\.isBundle).map(TCC.reset).allSatisfy { $0 }
        message = ok ? String(localized: "Cofnięto uprawnienia: \(label). Aplikacja zapyta o nie ponownie.")
                     : String(localized: "Nie udało się cofnąć wszystkich uprawnień: \(label).")
        load()
    }

    func removeNetworks() {
        guard let iface = wifiIface else { return }
        let list = Array(selectedNetworks)
        message = WiFi.remove(list, iface: iface)
            ? String(localized: "Zapomniano sieci: \(list.count).") : String(localized: "Anulowano lub błąd.")
        selectedNetworks = []
        load()
    }
}

struct PermissionsView: View {
    @ObservedObject var vm: PermissionsVM
    @Local private var toReset: (client: String, items: [TCCEntry])?
    @Local private var confirmWifi = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                PaneHeader(title: String(localized: "Uprawnienia i Wi-Fi"),
                           subtitle: String(localized: "Które aplikacje mają dostęp do kamery, mikrofonu, ekranu i plików – cofnij zbędne. Zapomnij stare sieci Wi-Fi.")) {
                    Button { vm.load() } label: { Label("Odśwież", systemImage: "arrow.clockwise") }.controlSize(.large)
                }
                .padding(.horizontal, -24)
                if let m = vm.message { Text(m).foregroundStyle(.secondary) }
                permissionsCard
                wifiCard
            }
            .padding(.horizontal, 24).padding(.bottom, 24)
        }
        .scrollContentBackground(.hidden)
        .onAppear { if !vm.loaded { vm.load() } }
        .alert(String(localized: "Cofnąć uprawnienia: \(toReset.map { vm.appName($0.client) } ?? "")?"),
               isPresented: Binding(get: { toReset != nil }, set: { if !$0 { toReset = nil } })) {
            Button("Cofnij", role: .destructive) {
                if let t = toReset { vm.reset(t.items, label: vm.appName(t.client)) }
                toReset = nil
            }
            Button("Anuluj", role: .cancel) { toReset = nil }
        } message: {
            Text("\(toReset?.items.map(\.serviceName).joined(separator: ", ") ?? "")\n\nAplikacja zapyta ponownie, gdy będzie potrzebować dostępu. Uprawnienia systemowe mogą wymagać hasła.")
        }
        .alert(String(localized: "Zapomnieć sieci: \(vm.selectedNetworks.count)?"), isPresented: $confirmWifi) {
            Button("Zapomnij", role: .destructive) { vm.removeNetworks() }
            Button("Anuluj", role: .cancel) {}
        } message: {
            Text("\(vm.selectedNetworks.sorted().joined(separator: ", "))\n\nMac przestanie łączyć się z nimi automatycznie. Jeśli zaznaczysz sieć, z którą masz teraz połączenie, Wi-Fi się rozłączy. Wymaga hasła administratora.")
        }
    }

    var permissionsCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Uprawnienia aplikacji").font(.headline)
                    Spacer()
                    Toggle("Pokaż także odmówione", isOn: $vm.showDenied).toggleStyle(.checkbox)
                }
                if !vm.loaded {
                    ProgressView().controlSize(.small)
                } else if vm.entries == nil {
                    Text("Lista uprawnień jest dostępna po nadaniu Pełnego dostępu do dysku.").foregroundStyle(.secondary)
                    Button("Otwórz ustawienia") { FS.openFullDiskAccessSettings() }
                } else if vm.byApp.isEmpty {
                    Text("Żadna aplikacja innej firmy nie ma specjalnych uprawnień.").foregroundStyle(.secondary)
                } else {
                    ForEach(vm.byApp, id: \.client) { app in
                        HStack(alignment: .top, spacing: 10) {
                            if let i = vm.appIcon(app.client) { Image(nsImage: i).resizable().frame(width: 24, height: 24) }
                            else { Image(systemName: "app.dashed").frame(width: 24, height: 24) }
                            VStack(alignment: .leading, spacing: 4) {
                                Text(vm.appName(app.client)).font(.body.weight(.semibold))
                                FlowTags(items: app.items)
                            }
                            Spacer()
                            Button("Cofnij…") { toReset = app }.controlSize(.small)
                                .disabled(!app.items.contains(where: \.isBundle))
                                .help(app.items.contains(where: \.isBundle) ? "" : String(localized: "Narzędzie bez identyfikatora pakietu – cofnij w Ustawieniach systemowych."))
                        }
                        .padding(.vertical, 3)
                        Divider().opacity(0.4)
                    }
                    HStack {
                        Text("Pojedyncze uprawnienia zmienisz też w Ustawieniach systemowych → Prywatność i ochrona.")
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Otwórz ustawienia") {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension")!)
                        }.controlSize(.small)
                    }
                }
            }
        }
    }

    var wifiCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Zapamiętane sieci Wi-Fi").font(.headline)
                    Spacer()
                    Button("Zapomnij zaznaczone…") { confirmWifi = true }.disabled(vm.selectedNetworks.isEmpty)
                }
                if vm.wifiIface == nil && vm.loaded {
                    Text("Ten Mac nie ma karty Wi-Fi.").foregroundStyle(.secondary)
                } else if vm.networks.isEmpty && vm.loaded {
                    Text("Brak zapamiętanych sieci.").foregroundStyle(.secondary)
                } else {
                    Text("Kolejność jak w systemie – na górze sieci preferowane. Sieci z pęku kluczy iCloud mogą wrócić z innych urządzeń.")
                        .font(.caption).foregroundStyle(.secondary)
                    ForEach(vm.networks, id: \.self) { n in
                        Toggle(isOn: Binding(get: { vm.selectedNetworks.contains(n) },
                                             set: { if $0 { vm.selectedNetworks.insert(n) } else { vm.selectedNetworks.remove(n) } })) {
                            Label(n, systemImage: "wifi")
                        }
                        .toggleStyle(.checkbox)
                    }
                }
            }
        }
    }
}

/// Uprawnienia jako „tagi” (zielone – zgoda, szare – odmowa).
struct FlowTags: View {
    let items: [TCCEntry]
    var body: some View {
        HStack(spacing: 6) {
            ForEach(items.prefix(8)) { e in
                Text(e.serviceName).font(.caption)
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background((e.allowed ? Color.green : Color.secondary).opacity(0.18), in: Capsule())
                    .foregroundStyle(e.allowed ? Color.green : Color.secondary)
            }
            if items.count > 8 { Text("+\(items.count - 8)").font(.caption).foregroundStyle(.secondary) }
        }
    }
}
