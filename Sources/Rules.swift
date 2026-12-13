import SwiftUI
import AppKit

/// Reguły folderów (jak Hazel): „w folderze X pliki typu Y starsze niż N dni”.
/// Domyślnie reguła tylko powiadamia; automatyczne przenoszenie do Kosza trzeba włączyć osobno. Zawsze tylko do Kosza.
struct FolderRule: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var folder: String
    var kinds: [String] = []           // DLKind.rawValue; puste = wszystkie
    var olderThan = 30                 // dni od dodania do folderu
    var auto = false                   // true = przenoś do Kosza bez pytania
    var enabled = false
    var lastRun: Date?

    var url: URL { URL(fileURLWithPath: (folder as NSString).expandingTildeInPath) }
    var kindSet: Set<DLKind> { Set(kinds.compactMap(DLKind.init(rawValue:))) }
}

enum RuleEngine {
    static let key = "folderRules"
    static let lastTickKey = "folderRulesLastTick"
    static let notifiedKey = "folderRulesNotified"
    static let partial: Set<String> = ["download", "crdownload", "part", "partial", "opdownload", "tmp"]

    static func defaults() -> [FolderRule] {
        let dl = "~/Downloads"
        return [
            FolderRule(name: String(localized: "Stare instalatory w Pobranych"), folder: dl, kinds: [DLKind.installers.rawValue], olderThan: 30),
            FolderRule(name: String(localized: "Stare archiwa w Pobranych"), folder: dl, kinds: [DLKind.archives.rawValue], olderThan: 90),
            FolderRule(name: String(localized: "Wszystko w Pobranych starsze niż pół roku"), folder: dl, olderThan: 180),
        ]
    }

    static func load() -> [FolderRule] {
        guard let d = UserDefaults.standard.data(forKey: key), let r = try? JSONDecoder().decode([FolderRule].self, from: d) else { return defaults() }
        return r
    }

    static func save(_ r: [FolderRule]) {
        if let d = try? JSONEncoder().encode(r) { UserDefaults.standard.set(d, forKey: key) }
    }

    /// Pliki spełniające regułę (bez ukrytych, chronionych i niedokończonych pobrań).
    static func matches(_ r: FolderRule, now: Date = Date()) -> [DLItem] {
        let dir = r.url
        guard FS.isDir(dir), !FS.isProtected(dir) || dir.path.hasPrefix(FS.home.path + "/") else { return [] }
        let kinds = r.kindSet
        let keys: Set<URLResourceKey> = [.addedToDirectoryDateKey, .creationDateKey, .isDirectoryKey, .isPackageKey]
        var out: [DLItem] = []
        for u in FS.children(dir) where !u.lastPathComponent.hasPrefix(".") && !partial.contains(u.pathExtension.lowercased()) {
            guard !FS.isProtected(u), !FS.isSymlink(u) else { continue }
            let v = try? u.resourceValues(forKeys: keys)
            let isDir = v?.isDirectory == true && v?.isPackage != true
            let kind = DLKind.of(u, isDir: isDir)
            if !kinds.isEmpty && !kinds.contains(kind) { continue }
            guard let added = v?.addedToDirectoryDate ?? v?.creationDate,
                  now.timeIntervalSince(added) >= Double(r.olderThan) * 86_400 else { continue }
            out.append(DLItem(url: u, kind: kind, size: FS.size(of: u), added: added))
        }
        return out.sorted { $0.size > $1.size }
    }

    /// Wywoływane co minutę z DiskMonitor; faktyczne sprawdzenie co 6 h.
    @MainActor static func tick() {
        let d = UserDefaults.standard
        if let last = d.object(forKey: lastTickKey) as? Date, Date().timeIntervalSince(last) < 6 * 3600 { return }
        d.set(Date(), forKey: lastTickKey)
        let rules = load().filter(\.enabled)
        guard !rules.isEmpty else { return }
        Task.detached(priority: .utility) {
            var updated = load()
            for r in rules {
                let m = matches(r)
                guard !m.isEmpty else { continue }
                let bytes = m.reduce(0) { $0 + $1.size }
                if r.auto {
                    var n = 0, b: Int64 = 0
                    for it in m where (try? FS.trash(it.url)) != nil { n += 1; b += it.size }
                    if let i = updated.firstIndex(where: { $0.id == r.id }) { updated[i].lastRun = Date() }
                    if n > 0 {
                        let (nn, bb) = (n, b)
                        await MainActor.run {
                            Notifier.shared.post(String(localized: "Reguła „\(r.name)”"),
                                                 String(localized: "Przeniesiono do Kosza: \(nn) (\(Fmt.bytes(bb)))"), pane: .rules, id: "rule-\(r.id)")
                        }
                    }
                } else {
                    // powiadom najwyżej raz na dobę dla danej reguły
                    var notified = (d.dictionary(forKey: notifiedKey) as? [String: Date]) ?? [:]
                    if let t = notified[r.id.uuidString], Date().timeIntervalSince(t) < 86_400 { continue }
                    notified[r.id.uuidString] = Date()
                    d.set(notified, forKey: notifiedKey)
                    let c = m.count
                    await MainActor.run {
                        Notifier.shared.post(String(localized: "Reguła „\(r.name)”"),
                                             String(localized: "\(c) plików (\(Fmt.bytes(bytes))) do przejrzenia."), pane: .rules, id: "rule-\(r.id)")
                    }
                }
            }
            save(updated)
        }
    }
}

@MainActor
final class RulesVM: ObservableObject {
    @Published var rules: [FolderRule] = RuleEngine.load() { didSet { RuleEngine.save(rules) } }
    @Published var preview: [UUID: [DLItem]] = [:]
    @Published var checking: Set<UUID> = []
    @Published var message: String?

    func check(_ r: FolderRule) {
        checking.insert(r.id)
        Task.detached(priority: .userInitiated) {
            let m = RuleEngine.matches(r)
            await MainActor.run { self.preview[r.id] = m; self.checking.remove(r.id) }
        }
    }

    func checkAll() { for r in rules { check(r) } }

    func run(_ r: FolderRule) {
        let items = preview[r.id] ?? RuleEngine.matches(r)
        var n = 0, b: Int64 = 0, fail = 0
        for it in items where FS.exists(it.url) {
            if (try? FS.trash(it.url)) != nil { n += 1; b += it.size } else { fail += 1 }
        }
        if let i = rules.firstIndex(where: { $0.id == r.id }) { rules[i].lastRun = Date() }
        preview[r.id] = []
        message = String(localized: "Reguła „\(r.name)”: przeniesiono do Kosza \(n) (\(Fmt.bytes(b)))") + (fail > 0 ? String(localized: " · nie udało się: \(fail)") : "")
    }

    func add() {
        rules.append(FolderRule(name: String(localized: "Nowa reguła"), folder: "~/Downloads"))
    }

    func delete(_ r: FolderRule) { rules.removeAll { $0.id == r.id }; preview[r.id] = nil }
}

struct RulesView: View {
    @ObservedObject var vm: RulesVM
    @Local private var runRule: FolderRule?
    @Local private var autoRule: FolderRule?

    var body: some View {
        VStack(spacing: 0) {
            PaneHeader(title: String(localized: "Reguły folderów"), subtitle: String(localized: "Automatyczne porządki: np. instalatory w Pobranych starsze niż 30 dni. Pliki trafiają tylko do Kosza.")) {
                HStack {
                    Button { vm.checkAll() } label: { Label("Sprawdź wszystkie", systemImage: "magnifyingglass") }
                    Button { vm.add() } label: { Label("Dodaj regułę", systemImage: "plus") }.buttonStyle(.glassProminent)
                }
                .controlSize(.large)
            }
            ScrollView {
                VStack(spacing: 12) {
                    ForEach($vm.rules) { $r in ruleCard($r) }
                    Text("Włączone reguły są sprawdzane co 6 godzin, gdy Czysty Dysk działa (także w pasku menu). Bez opcji „Automatycznie” dostaniesz tylko powiadomienie.")
                        .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 20).padding(.bottom, 20)
            }
            if let m = vm.message {
                Divider()
                Text(m).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(14)
            }
        }
        .onAppear { if vm.preview.isEmpty { vm.checkAll() } }
        .alert("Przenieść pliki z reguły „\(runRule?.name ?? "")” do Kosza?", isPresented: Binding(get: { runRule != nil }, set: { if !$0 { runRule = nil } })) {
            Button("Przenieś", role: .destructive) { if let r = runRule { vm.run(r) }; runRule = nil }
            Button("Anuluj", role: .cancel) { runRule = nil }
        } message: {
            let m = runRule.flatMap { vm.preview[$0.id] } ?? []
            Text(String(localized: "\(m.count) plików (\(Fmt.bytes(m.reduce(0) { $0 + $1.size }))) – można je przywrócić z Kosza."))
        }
        .alert("Włączyć automatyczne przenoszenie do Kosza?", isPresented: Binding(get: { autoRule != nil }, set: { if !$0 { autoRule = nil } })) {
            Button("Włącz") {
                if let r = autoRule, let i = vm.rules.firstIndex(where: { $0.id == r.id }) { vm.rules[i].auto = true }
                autoRule = nil
            }
            Button("Anuluj", role: .cancel) { autoRule = nil }
        } message: {
            Text("Pliki spełniające regułę będą trafiać do Kosza bez pytania (co 6 godzin). Dostaniesz powiadomienie, a wszystko można przywrócić z Kosza.")
        }
    }

    @ViewBuilder
    func ruleCard(_ r: Binding<FolderRule>) -> some View {
        let rule = r.wrappedValue
        let found = vm.preview[rule.id]
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Toggle("", isOn: r.enabled).labelsHidden().toggleStyle(.switch)
                TextField("Nazwa", text: r.name).textFieldStyle(.plain).font(.headline)
                Spacer()
                Button(role: .destructive) { vm.delete(rule) } label: { Image(systemName: "trash") }.buttonStyle(.borderless)
            }
            HStack(spacing: 12) {
                Button {
                    let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false
                    p.directoryURL = rule.url
                    if p.runModal() == .OK, let u = p.url {
                        r.wrappedValue.folder = u.path.replacingOccurrences(of: FS.home.path, with: "~")
                        vm.check(r.wrappedValue)
                    }
                } label: { Label(rule.folder, systemImage: "folder") }
                Menu {
                    Button { r.wrappedValue.kinds = []; vm.check(r.wrappedValue) } label: {
                        if rule.kinds.isEmpty { Label("Wszystko", systemImage: "checkmark") } else { Text("Wszystko") }
                    }
                    Divider()
                    ForEach(DLKind.allCases) { k in
                        Button {
                            var s = rule.kinds
                            if let i = s.firstIndex(of: k.rawValue) { s.remove(at: i) } else { s.append(k.rawValue) }
                            r.wrappedValue.kinds = s; vm.check(r.wrappedValue)
                        } label: {
                            if rule.kinds.contains(k.rawValue) { Label(k.title, systemImage: "checkmark") } else { Text(k.title) }
                        }
                    }
                } label: {
                    Text(rule.kinds.isEmpty ? String(localized: "Wszystko") : rule.kindSet.map(\.title).sorted().joined(separator: ", "))
                }
                .fixedSize()
                Picker("Starsze niż", selection: r.olderThan) {
                    Text("7 dni").tag(7); Text("14 dni").tag(14); Text("30 dni").tag(30); Text("60 dni").tag(60)
                    Text("90 dni").tag(90); Text("180 dni").tag(180); Text("365 dni").tag(365)
                }
                .fixedSize()
                .onChange(of: rule.olderThan) { _, _ in vm.check(r.wrappedValue) }
                Spacer()
            }
            HStack {
                Toggle("Automatycznie do Kosza", isOn: Binding(get: { rule.auto }, set: { v in
                    if v { autoRule = rule } else { r.wrappedValue.auto = false }
                }))
                .toggleStyle(.checkbox).disabled(!rule.enabled)
                Spacer()
                if vm.checking.contains(rule.id) { ProgressView().controlSize(.small) }
                else if let f = found {
                    Text(f.isEmpty ? String(localized: "Brak pasujących plików") : String(localized: "Pasuje: \(f.count) · \(Fmt.bytes(f.reduce(0) { $0 + $1.size }))"))
                        .foregroundStyle(.secondary)
                }
                if let l = rule.lastRun { Text(String(localized: "ostatnio: \(Fmt.date(l))")).font(.caption).foregroundStyle(.tertiary) }
                Button("Pokaż") { if let f = found { FS.reveal(f.prefix(50).map(\.url)) } }.disabled(found?.isEmpty ?? true)
                Button("Przenieś teraz…") { runRule = rule }.disabled(found?.isEmpty ?? true)
            }
            .controlSize(.small)
        }
        .padding(14)
        .glassEffect(.regular, in: .rect(cornerRadius: 16))
    }
}
