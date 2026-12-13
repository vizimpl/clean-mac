import SwiftUI
import AppKit
import Charts

struct SpaceEntry: Identifiable {
    var id: URL { url }
    let url: URL
    let isDir: Bool
    var size: Int64?
    var name: String { url.lastPathComponent }
}

@MainActor
final class SpaceVM: ObservableObject {
    @Published var current: URL = FS.home
    @Published var entries: [SpaceEntry] = []
    @Published var computing = false
    @Published var history: [URL] = []
    private var token = CancelToken()
    /// zapamiętane rozmiary – powrót do odwiedzonego folderu jest natychmiastowy
    private var memo: [URL: Int64] = [:]

    var total: Int64 { entries.reduce(0) { $0 + ($1.size ?? 0) } }
    var maxSize: Int64 { entries.compactMap(\.size).max() ?? 1 }

    func open(_ u: URL, push: Bool = true) {
        if push && u != current { history.append(current) }
        current = u
        load()
    }

    func back() { if let p = history.popLast() { open(p, push: false) } }
    func up() { let p = current.deletingLastPathComponent(); if p.path != current.path { open(p) } }

    func load() {
        token.cancelled = true
        let t = CancelToken()
        token = t
        let dir = current
        entries = FS.children(dir).filter { !FS.isSymlink($0) }
            .map { SpaceEntry(url: $0, isDir: FS.isDir($0), size: memo[$0]) }
            .sorted { ($0.size ?? -1) > ($1.size ?? -1) }
        let urls = entries.filter { $0.size == nil }.map(\.url)
        computing = !urls.isEmpty
        guard computing else { return }
        Task.detached(priority: .userInitiated) {
            await withTaskGroup(of: (URL, Int64).self) { group in
                var it = urls.makeIterator()
                var running = 0
                func addNext() -> Bool {
                    guard let u = it.next() else { return false }
                    group.addTask { (u, FS.size(of: u) { t.cancelled }) }
                    return true
                }
                while running < 6, addNext() { running += 1 }
                for await (u, s) in group {
                    if t.cancelled { group.cancelAll(); break }
                    _ = addNext()
                    await MainActor.run {
                        guard self.token === t, let i = self.entries.firstIndex(where: { $0.url == u }) else { return }
                        self.entries[i].size = s
                        self.memo[u] = s
                        self.entries.sort { ($0.size ?? -1) > ($1.size ?? -1) }
                    }
                }
            }
            await MainActor.run { if self.token === t { self.computing = false } }
        }
    }

    /// Odśwież bieżący folder bez zapamiętanych wyników.
    func rescan() {
        for e in entries { memo[e.url] = nil }
        load()
    }

    func trash(_ e: SpaceEntry) -> Bool {
        guard !FS.isProtected(e.url), (try? FS.trash(e.url)) != nil else { return false }
        entries.removeAll { $0.id == e.id }
        let gone = e.url.path
        memo = memo.filter { !$0.key.path.hasPrefix(gone) && !gone.hasPrefix($0.key.path + "/") }
        return true
    }
}

struct SpaceMapView: View {
    @EnvironmentObject var vm: SpaceVM
    @Local private var toTrash: SpaceEntry?
    @Local private var error: String?
    @AppStorage("spaceChart") private var asChart = true

    var body: some View {
        VStack(spacing: 0) {
            PaneHeader(title: String(localized: "Mapa miejsca"), subtitle: String(localized: "Zobacz, które foldery zajmują najwięcej. Dwuklik – wejdź do folderu.")) {
                HStack {
                    Button { vm.open(FS.home) } label: { Label("Katalog domowy", systemImage: "house") }
                    Button { vm.open(URL(fileURLWithPath: "/")) } label: { Label("Cały dysk", systemImage: "internaldrive") }
                    Button { if let u = FolderPicker.choose() { vm.open(u) } } label: { Label("Wybierz…", systemImage: "folder") }
                }
            }
            HStack(spacing: 6) {
                Button { vm.back() } label: { Image(systemName: "chevron.left") }.disabled(vm.history.isEmpty)
                Button { vm.up() } label: { Image(systemName: "arrow.up") }.disabled(vm.current.path == "/")
                breadcrumbs
                Spacer()
                if vm.computing { ProgressView().controlSize(.small) }
                Picker("", selection: $asChart) {
                    Image(systemName: "chart.pie").tag(true).help(String(localized: "Wykres"))
                    Image(systemName: "list.bullet").tag(false).help(String(localized: "Lista"))
                }
                .pickerStyle(.segmented).frame(width: 90)
                Button { vm.rescan() } label: { Image(systemName: "arrow.clockwise") }.help("Przelicz ponownie")
                Text(Fmt.bytes(vm.total)).font(.headline).monospacedDigit()
            }
            .padding(.horizontal, 20).padding(.bottom, 8)

            if asChart {
                SpaceDonut(vm: vm, toTrash: $toTrash)
            } else {
            List(vm.entries) { e in
                HStack(spacing: 10) {
                    Image(nsImage: Icons.of(e.url.path)).resizable().frame(width: 22, height: 22)
                    Text(e.name).lineLimit(1).truncationMode(.middle).frame(minWidth: 160, maxWidth: 320, alignment: .leading)
                    GeometryReader { geo in
                        let frac = Double(e.size ?? 0) / Double(max(vm.maxSize, 1))
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.secondary.opacity(0.12))
                            Capsule().fill(LinearGradient(colors: [.teal, .blue], startPoint: .leading, endPoint: .trailing))
                                .frame(width: max(2, geo.size.width * frac))
                        }
                    }
                    .frame(height: 8)
                    Text(e.size.map(Fmt.bytes) ?? "…").monospacedDigit().frame(width: 80, alignment: .trailing)
                    Text(e.size.map { vm.total > 0 ? String(format: "%.0f%%", Double($0) / Double(vm.total) * 100) : "" } ?? "")
                        .font(.caption).foregroundStyle(.secondary).frame(width: 36, alignment: .trailing)
                    Image(systemName: "chevron.right").foregroundStyle(.tertiary).opacity(e.isDir && !isPackage(e) ? 1 : 0)
                }
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { if e.isDir && !isPackage(e) { vm.open(e.url) } }
                .contextMenu {
                    Button("Pokaż w Finderze") { FS.reveal([e.url]) }
                    if e.isDir && !isPackage(e) { Button("Otwórz tutaj") { vm.open(e.url) } }
                    Divider()
                    Button("Przenieś do Kosza…") { toTrash = e }.disabled(FS.isProtected(e.url))
                }
            }
            .overlay { if vm.entries.isEmpty && !vm.computing { Text("Pusty folder lub brak dostępu.").foregroundStyle(.secondary) } }
            }
        }
        .onAppear { if vm.entries.isEmpty { vm.load() } }
        .alert("Przenieść „\(toTrash?.name ?? "")” do Kosza?", isPresented: Binding(get: { toTrash != nil }, set: { if !$0 { toTrash = nil } })) {
            Button("Przenieś", role: .destructive) {
                if let e = toTrash, !vm.trash(e) { error = String(localized: "Nie udało się przenieść do Kosza (brak uprawnień?).") }
                toTrash = nil
            }
            Button("Anuluj", role: .cancel) { toTrash = nil }
        } message: { Text(toTrash.flatMap { $0.size }.map { "Rozmiar: \(Fmt.bytes($0))" } ?? "") }
        .alert(error ?? "", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) { Button("OK") {} }
    }

    func isPackage(_ e: SpaceEntry) -> Bool { NSWorkspace.shared.isFilePackage(atPath: e.url.path) }

    var breadcrumbs: some View {
        let comps = vm.current.pathComponents
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 2) {
                ForEach(Array(comps.enumerated()), id: \.offset) { i, c in
                    if i > 0 { Image(systemName: "chevron.compact.right").foregroundStyle(.tertiary) }
                    Button(c == "/" ? String(localized: "Macintosh HD") : c) {
                        let path = NSString.path(withComponents: Array(comps.prefix(i + 1)))
                        vm.open(URL(fileURLWithPath: path))
                    }
                    .buttonStyle(.borderless)
                }
            }
        }
    }
}


/// Wykres kołowy (pierścień) zawartości folderu – jak w DaisyDisk; klik w wycinek lub legendę wybiera folder.
struct SpaceDonut: View {
    @ObservedObject var vm: SpaceVM
    @Binding var toTrash: SpaceEntry?
    @Local private var angle: Int64?
    @Local private var picked: URL?

    static let palette: [Color] = [.blue, .teal, .mint, .green, .yellow, .orange, .red, .pink, .purple, .indigo, .cyan, .brown]

    struct Slice: Identifiable { let id: String; let name: String; let size: Int64; let entry: SpaceEntry?; let color: Color }

    var slices: [Slice] {
        let sized = vm.entries.filter { ($0.size ?? 0) > 0 }
        let top = sized.prefix(11)
        var out = top.enumerated().map { i, e in
            Slice(id: e.url.path, name: e.name, size: e.size ?? 0, entry: e, color: Self.palette[i % Self.palette.count])
        }
        let rest = sized.dropFirst(11).reduce(0) { $0 + ($1.size ?? 0) }
        if rest > 0 { out.append(Slice(id: "_inne", name: String(localized: "Pozostałe (\(sized.count - 11))"), size: rest, entry: nil, color: .gray)) }
        return out
    }

    var selected: Slice? {
        let s = slices
        if let p = picked { return s.first { $0.entry?.url == p } }
        guard let a = angle else { return nil }
        var acc: Int64 = 0
        for x in s { acc += x.size; if a <= acc { return x } }
        return nil
    }

    var body: some View {
        let s = slices
        HStack(alignment: .center, spacing: 28) {
            ZStack {
                Chart(s) { x in
                    SectorMark(angle: .value("Rozmiar", x.size), innerRadius: .ratio(0.58), angularInset: 1.2)
                        .cornerRadius(5)
                        .foregroundStyle(x.color)
                        .opacity(selected == nil || selected?.id == x.id ? 1 : 0.35)
                }
                .chartAngleSelection(value: $angle)
                .onChange(of: angle) { _, v in if v != nil { picked = nil } }
                VStack(spacing: 4) {
                    if let sel = selected {
                        Text(sel.name).font(.headline).lineLimit(2).multilineTextAlignment(.center).frame(maxWidth: 170)
                        Text(Fmt.bytes(sel.size)).font(.title2.bold()).monospacedDigit()
                        Text(vm.total > 0 ? String(format: "%.0f%%", Double(sel.size) / Double(vm.total) * 100) : "")
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text(vm.current.lastPathComponent).font(.headline).lineLimit(1).frame(maxWidth: 170)
                        Text(Fmt.bytes(vm.total)).font(.title2.bold()).monospacedDigit()
                        if vm.computing { ProgressView().controlSize(.small) }
                    }
                }
            }
            .frame(minWidth: 300, maxWidth: 460, minHeight: 300, maxHeight: 460)
            .aspectRatio(1, contentMode: .fit)

            VStack(alignment: .leading, spacing: 6) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(s) { x in
                            HStack(spacing: 8) {
                                Circle().fill(x.color).frame(width: 10, height: 10)
                                Text(x.name).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Text(Fmt.bytes(x.size)).monospacedDigit().foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 3).padding(.horizontal, 8)
                            .background(selected?.id == x.id ? Color.accentColor.opacity(0.15) : .clear, in: .rect(cornerRadius: 6))
                            .contentShape(Rectangle())
                            .onTapGesture { picked = x.entry?.url; angle = nil }
                            .onTapGesture(count: 2) { if let e = x.entry, e.isDir, !NSWorkspace.shared.isFilePackage(atPath: e.url.path) { vm.open(e.url) } }
                        }
                    }
                }
                if let e = selected?.entry {
                    HStack {
                        if e.isDir && !NSWorkspace.shared.isFilePackage(atPath: e.url.path) {
                            Button { picked = nil; angle = nil; vm.open(e.url) } label: { Label("Otwórz tutaj", systemImage: "arrow.down.right.circle") }
                                .buttonStyle(.glassProminent)
                        }
                        Button("Pokaż w Finderze") { FS.reveal([e.url]) }
                        Button("Przenieś do Kosza…") { toTrash = e }.disabled(FS.isProtected(e.url))
                    }
                    .controlSize(.small)
                }
            }
            .frame(maxWidth: 360)
        }
        .padding(.horizontal, 24).padding(.bottom, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay { if vm.entries.isEmpty && !vm.computing { Text("Pusty folder lub brak dostępu.").foregroundStyle(.secondary) } }
        .onChange(of: vm.current) { _, _ in picked = nil; angle = nil }
    }
}
