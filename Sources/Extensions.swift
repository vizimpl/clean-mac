import SwiftUI
import AppKit

struct ExtItem: Identifiable {
    let id = UUID()
    let group: String
    let name: String
    let path: URL
    var size: Int64 = 0
    var bundleId: String? = nil
    var parent: String? = nil
    var enabled: Bool? = nil   // tylko rozszerzenia aplikacji (pluginkit)
    var system: Bool { path.path.hasPrefix("/Library/") }
}

enum Extensions {
    static let fileGroups: [(String, [String])] = [
        (String(localized: "Wtyczki Quick Look"), ["~/Library/QuickLook", "/Library/QuickLook"]),
        (String(localized: "Importery Spotlight"), ["~/Library/Spotlight", "/Library/Spotlight"]),
        (String(localized: "Panele preferencji"), ["~/Library/PreferencePanes", "/Library/PreferencePanes"]),
        (String(localized: "Wtyczki internetowe"), ["~/Library/Internet Plug-Ins", "/Library/Internet Plug-Ins"]),
        (String(localized: "Wygaszacze ekranu"), ["~/Library/Screen Savers", "/Library/Screen Savers"]),
        (String(localized: "Wtyczki audio (Audio Units, VST)"), ["~/Library/Audio/Plug-Ins/Components", "/Library/Audio/Plug-Ins/Components",
                                              "~/Library/Audio/Plug-Ins/VST", "/Library/Audio/Plug-Ins/VST",
                                              "~/Library/Audio/Plug-Ins/VST3", "/Library/Audio/Plug-Ins/VST3"]),
        (String(localized: "Wtyczki OFX (DaVinci Resolve i inne)"), ["/Library/OFX/Plugins"]),
    ]

    static let sdkNames: [String: String] = [
        "com.apple.Safari.web-extension": "Safari", "com.apple.Safari.extension": "Safari",
        "com.apple.Safari.content-blocker": String(localized: "Safari – blokowanie treści"),
        "com.apple.share-services": String(localized: "Udostępnianie"), "com.apple.FinderSync": "Finder",
        "com.apple.widgetkit-extension": String(localized: "Widżety"), "com.apple.quicklook.preview": String(localized: "Quick Look"),
        "com.apple.quicklook.thumbnail": String(localized: "Miniatury"), "com.apple.photo-editing": String(localized: "Edycja zdjęć"),
        "com.apple.services": String(localized: "Akcje"), "com.apple.fileprovider-nonui": String(localized: "Dostawca plików"),
        "com.apple.spotlight.import": "Spotlight", "com.apple.appintents-extension": String(localized: "Skróty"),
    ]

    static func files() -> [ExtItem] {
        var out: [ExtItem] = []
        for (group, dirs) in fileGroups {
            for d in dirs {
                let dir = URL(fileURLWithPath: (d as NSString).expandingTildeInPath)
                for c in FS.children(dir) where !c.lastPathComponent.hasPrefix(".") {
                    out.append(ExtItem(group: group, name: c.deletingPathExtension().lastPathComponent, path: c,
                                       size: FS.size(of: c), bundleId: Bundle(url: c)?.bundleIdentifier))
                }
            }
        }
        return out
    }

    /// Rozszerzenia aplikacji innych niż Apple (pluginkit).
    static func appExtensions() -> [ExtItem] {
        let out = Shell.run("/usr/bin/pluginkit", ["-mAvvv"], timeout: 30).out
        var items: [ExtItem] = []
        var cur: [String: String] = [:]
        var header = ""
        func flush() {
            guard !header.isEmpty, let path = cur["Path"] else { return }
            defer { cur = [:]; header = "" }
            if path.hasPrefix("/System/") || (cur["Parent Bundle"] ?? "").hasPrefix("/System/") { return }
            let idPart = header.dropFirst(1).trimmingCharacters(in: .whitespaces)
            let bid = String(idPart.split(separator: "(").first ?? "")
            if bid.hasPrefix("com.apple.") { return }
            let flag = header.first ?? " "
            let sdk = cur["SDK"] ?? ""
            items.append(ExtItem(group: String(localized: "Rozszerzenia aplikacji – ") + (sdkNames[sdk] ?? "inne"),
                                 name: cur["Display Name"] ?? bid, path: URL(fileURLWithPath: path), bundleId: bid,
                                 parent: cur["Parent Name"], enabled: flag != "-"))
        }
        for line in out.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("\t") {
                let kv = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                if kv.count == 2 { cur[kv[0]] = kv[1] }
            } else if line.trimmingCharacters(in: .whitespaces).isEmpty {
                flush()
            } else {
                flush()
                header = String(line)
            }
        }
        flush()
        // ta sama wtyczka może być zarejestrowana kilka razy (-A) – zostaw pierwszą
        var seen = Set<String>()
        return items.filter { seen.insert($0.bundleId ?? $0.path.path).inserted }
    }

    static func setEnabled(_ id: String, _ on: Bool) -> Bool {
        Shell.run("/usr/bin/pluginkit", ["-e", on ? "use" : "ignore", "-i", id]).status == 0
    }
}

@MainActor
final class ExtensionsVM: ObservableObject {
    @Published var items: [ExtItem] = []
    @Published var loading = false
    @Published var message: String?

    var groups: [String] { Array(Set(items.map(\.group))).sorted() }

    func load() {
        loading = true
        Task.detached(priority: .userInitiated) {
            let all = Extensions.files() + Extensions.appExtensions()
            await MainActor.run { self.items = all; self.loading = false }
        }
    }

    func toggle(_ e: ExtItem) {
        guard let id = e.bundleId, let on = e.enabled else { return }
        if Extensions.setEnabled(id, !on), let i = items.firstIndex(where: { $0.id == e.id }) {
            items[i].enabled = !on
            message = on ? String(localized: "\(e.name): wyłączono.") : String(localized: "\(e.name): włączono.")
        }
    }

    func remove(_ e: ExtItem) {
        var ok = (try? FS.trash(e.path)) != nil
        if !ok && e.system { ok = Shell.adminRemove([e.path]) }
        if ok { items.removeAll { $0.id == e.id } }
        message = ok ? String(localized: "Usunięto: \(e.name).") : String(localized: "Nie udało się usunąć: \(e.name).")
    }
}

struct ExtensionsView: View {
    @ObservedObject var vm: ExtensionsVM
    @Local private var toRemove: ExtItem?

    var body: some View {
        VStack(spacing: 0) {
            PaneHeader(title: String(localized: "Rozszerzenia"), subtitle: String(localized: "Wtyczki i rozszerzenia doinstalowane przez aplikacje. Wyłącz lub usuń te, których nie używasz.")) {
                Button { vm.load() } label: { Label("Odśwież", systemImage: "arrow.clockwise") }.controlSize(.large)
            }
            List {
                ForEach(vm.groups, id: \.self) { g in
                    Section(g) {
                        ForEach(vm.items.filter { $0.group == g }) { e in
                            HStack(spacing: 10) {
                                Image(nsImage: Icons.of(e.path.path)).resizable().frame(width: 22, height: 22)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(e.name).lineLimit(1)
                                    Text(e.parent.map { String(localized: "Z aplikacji: \($0)") } ?? e.path.path.replacingOccurrences(of: FS.home.path, with: "~"))
                                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                }
                                Spacer()
                                if e.size > 0 { Text(Fmt.bytes(e.size)).font(.caption).monospacedDigit().foregroundStyle(.secondary) }
                                if let on = e.enabled {
                                    Toggle("", isOn: Binding(get: { on }, set: { _ in vm.toggle(e) }))
                                        .toggleStyle(.switch).labelsHidden().controlSize(.small)
                                } else {
                                    Button { toRemove = e } label: { Image(systemName: "trash") }.buttonStyle(.borderless)
                                }
                            }
                            .contextMenu { Button("Pokaż w Finderze") { FS.reveal([e.path]) } }
                        }
                    }
                }
            }
            .overlay {
                if vm.loading && vm.items.isEmpty { ProgressView() }
                else if !vm.loading && vm.items.isEmpty { Text("Brak doinstalowanych rozszerzeń.").foregroundStyle(.secondary) }
            }
            Divider()
            HStack {
                Text(vm.message ?? String(localized: "Rozszerzenia aplikacji usuwa się razem z aplikacją – tu można je tylko wyłączyć.")).foregroundStyle(.secondary)
                Spacer()
            }
            .padding(14)
        }
        .onAppear { if vm.items.isEmpty { vm.load() } }
        .alert("Usunąć „\(toRemove?.name ?? "")”?", isPresented: Binding(get: { toRemove != nil }, set: { if !$0 { toRemove = nil } })) {
            Button("Usuń", role: .destructive) { if let e = toRemove { vm.remove(e) }; toRemove = nil }
            Button("Anuluj", role: .cancel) { toRemove = nil }
        } message: {
            Text(toRemove?.group.contains("audio") == true || toRemove?.group.contains("OFX") == true
                 ? "Projekty korzystające z tej wtyczki stracą jej efekt. Plik trafi do Kosza (wtyczki systemowe – po podaniu hasła)."
                 : "Plik trafi do Kosza (elementy systemowe – po podaniu hasła).")
        }
    }
}
