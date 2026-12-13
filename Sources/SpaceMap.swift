import SwiftUI
import AppKit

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
                Button { vm.rescan() } label: { Image(systemName: "arrow.clockwise") }.help("Przelicz ponownie")
                Text(Fmt.bytes(vm.total)).font(.headline).monospacedDigit()
            }
            .padding(.horizontal, 20).padding(.bottom, 8)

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
