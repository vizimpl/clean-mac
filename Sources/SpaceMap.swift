import SwiftUI
import AppKit
import Charts

struct SpaceEntry: Identifiable {
    var id: URL { url }
    let url: URL
    let isDir: Bool
    var size: Int64?
    /// zawartość folderu (drugi pierścień wykresu)
    var parts: [SpacePart]? = nil
    var name: String { url.lastPathComponent }
}

struct SpacePart: Hashable {
    let name: String
    let size: Int64
    let isDir: Bool
}

extension FS {
    /// Rozmiar folderu i jego bezpośrednich elementów w jednym przejściu fts.
    static func sizeBreakdown(of u: URL, isCancelled: () -> Bool = { false }) -> (Int64, [SpacePart]) {
        var st = stat()
        guard lstat(u.path, &st) == 0, st.st_mode & S_IFMT == S_IFDIR else { return (size(of: u, isCancelled: isCancelled), []) }
        guard let root = strdup(u.path) else { return (0, []) }
        defer { free(root) }
        var paths: [UnsafeMutablePointer<CChar>?] = [root, nil]
        guard let fts = fts_open(&paths, FTS_PHYSICAL | FTS_NOCHDIR, nil) else { return (0, []) }
        defer { fts_close(fts) }
        var total: Int64 = 0
        var buckets: [String: (Int64, Bool)] = [:]
        var current = ""
        var seenLinks = Set<UInt64>()
        var n = 0
        while let ent = fts_read(fts) {
            let info = Int32(ent.pointee.fts_info)
            let level = Int(ent.pointee.fts_level)
            if level == 1 && info != FTS_DP {
                current = (String(cString: ent.pointee.fts_path) as NSString).lastPathComponent
                if buckets[current] == nil { buckets[current] = (0, info == FTS_D) }
            }
            if info == FTS_F, let sp = ent.pointee.fts_statp {
                let s = sp.pointee
                if s.st_nlink > 1 {
                    let key = (UInt64(UInt32(bitPattern: s.st_dev)) << 40) ^ UInt64(s.st_ino)
                    if !seenLinks.insert(key).inserted { continue }
                }
                let b = Int64(s.st_blocks) * 512
                total += b
                if level >= 1 { buckets[current, default: (0, false)].0 += b }
            }
            n += 1
            if n % 4000 == 0 && isCancelled() { break }
        }
        let parts = buckets.map { SpacePart(name: $0.key, size: $0.value.0, isDir: $0.value.1) }.filter { $0.size > 0 }.sorted { $0.size > $1.size }
        return (total, Array(parts.prefix(40)))
    }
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
    private var memoParts: [URL: [SpacePart]] = [:]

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
            .map { SpaceEntry(url: $0, isDir: FS.isDir($0), size: memo[$0], parts: memoParts[$0]) }
            .sorted { ($0.size ?? -1) > ($1.size ?? -1) }
        let urls = entries.filter { $0.size == nil }.map(\.url)
        computing = !urls.isEmpty
        guard computing else { return }
        Task.detached(priority: .userInitiated) {
            await withTaskGroup(of: (URL, Int64, [SpacePart]).self) { group in
                var it = urls.makeIterator()
                var running = 0
                func addNext() -> Bool {
                    guard let u = it.next() else { return false }
                    group.addTask { let (s, p) = FS.sizeBreakdown(of: u) { t.cancelled }; return (u, s, p) }
                    return true
                }
                while running < 6, addNext() { running += 1 }
                for await (u, s, p) in group {
                    if t.cancelled { group.cancelAll(); break }
                    _ = addNext()
                    await MainActor.run {
                        guard self.token === t, let i = self.entries.firstIndex(where: { $0.url == u }) else { return }
                        self.entries[i].size = s
                        self.entries[i].parts = p
                        self.memo[u] = s
                        self.memoParts[u] = p
                        self.entries.sort { ($0.size ?? -1) > ($1.size ?? -1) }
                    }
                }
            }
            await MainActor.run { if self.token === t { self.computing = false } }
        }
    }

    /// Odśwież bieżący folder bez zapamiętanych wyników.
    func rescan() {
        for e in entries { memo[e.url] = nil; memoParts[e.url] = nil }
        load()
    }

    func trash(_ e: SpaceEntry) -> Bool {
        guard !FS.isProtected(e.url), (try? FS.trash(e.url)) != nil else { return false }
        entries.removeAll { $0.id == e.id }
        // element z drugiego pierścienia – popraw rozmiar folderu nadrzędnego
        if let i = entries.firstIndex(where: { $0.url == e.url.deletingLastPathComponent() }) {
            entries[i].size = max(0, (entries[i].size ?? 0) - (e.size ?? 0))
            entries[i].parts?.removeAll { $0.name == e.name }
        }
        let gone = e.url.path
        memo = memo.filter { !$0.key.path.hasPrefix(gone) && !gone.hasPrefix($0.key.path + "/") }
        memoParts = memoParts.filter { !$0.key.path.hasPrefix(gone) && !gone.hasPrefix($0.key.path + "/") }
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
                SpaceSunburst(vm: vm, toTrash: $toTrash)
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



/// Wykres wielopoziomowy (sunburst, jak w DaisyDisk): pierścień wewnętrzny – zawartość folderu,
/// zewnętrzny – zawartość podfolderów. Najechanie podświetla, kliknięcie przypina, dwuklik wchodzi do folderu.
/// Wybrany element zostaje po zjechaniu kursorem z wykresu, więc przyciski obok da się kliknąć.
struct SpaceSunburst: View {
    @ObservedObject var vm: SpaceVM
    @Binding var toTrash: SpaceEntry?
    @Local private var hover: String?
    @Local private var pinned: String?
    /// ostatnio wskazany wycinek – nie znika po zjechaniu z wykresu (przyciski muszą zostać klikalne)
    @Local private var last: String?

    static let palette: [Color] = [.blue, .teal, .mint, .green, .yellow, .orange, .red, .pink, .purple, .indigo, .cyan, .brown]
    static let ring0: (CGFloat, CGFloat) = (0.36, 0.66)
    static let ring1: (CGFloat, CGFloat) = (0.675, 0.98)

    struct Seg: Identifiable {
        let id: String
        let name: String
        let size: Int64
        let url: URL?
        let isDir: Bool
        let color: Color
        let start: Double      // stopnie od góry, zgodnie z ruchem wskazówek zegara
        let end: Double
        let ring: Int
        let parent: String?
        let filler: Bool       // reszta folderu w pierścieniu zewnętrznym
    }

    var segments: [Seg] {
        let sized = vm.entries.filter { ($0.size ?? 0) > 0 }
        let total = Double(sized.reduce(0) { $0 + ($1.size ?? 0) })
        guard total > 0 else { return [] }
        var out: [Seg] = []
        var a = 0.0
        let top = Array(sized.prefix(14))
        for (i, e) in top.enumerated() {
            let size = e.size ?? 0
            let span = Double(size) / total * 360
            let color = Self.palette[i % Self.palette.count]
            out.append(Seg(id: e.url.path, name: e.name, size: size, url: e.url, isDir: e.isDir && !isPackage(e.url),
                           color: color, start: a, end: a + span, ring: 0, parent: nil, filler: false))
            // drugi pierścień – tylko dla wycinków większych niż ~3°
            if span > 3, let parts = e.parts, !parts.isEmpty, e.isDir, !isPackage(e.url) {
                var b = a
                var used: Int64 = 0
                for (j, p) in parts.prefix(10).enumerated() {
                    let ps = Double(p.size) / Double(max(size, 1)) * span
                    if ps < 0.8 { break }
                    let u = e.url.appendingPathComponent(p.name)
                    out.append(Seg(id: u.path, name: p.name, size: p.size, url: u, isDir: p.isDir && !isPackage(u),
                                   color: color.opacity(j % 2 == 0 ? 0.78 : 0.6), start: b, end: b + ps, ring: 1, parent: e.url.path, filler: false))
                    b += ps; used += p.size
                }
                if size - used > 0, a + span - b > 0.5 {
                    out.append(Seg(id: e.url.path + "/_reszta", name: String(localized: "Pozostałe pliki"), size: size - used, url: nil, isDir: false,
                                   color: color.opacity(0.22), start: b, end: a + span, ring: 1, parent: e.url.path, filler: true))
                }
            }
            a += span
        }
        let rest = sized.dropFirst(14)
        if !rest.isEmpty {
            let rs = rest.reduce(0) { $0 + ($1.size ?? 0) }
            out.append(Seg(id: "_inne", name: String(localized: "Pozostałe (\(rest.count))"), size: rs, url: nil, isDir: false,
                           color: .gray, start: a, end: 360, ring: 0, parent: nil, filler: false))
        }
        return out
    }

    func isPackage(_ u: URL) -> Bool { NSWorkspace.shared.isFilePackage(atPath: u.path) }

    func hit(_ p: CGPoint, in size: CGSize, _ segs: [Seg]) -> Seg? {
        let R = min(size.width, size.height) / 2
        guard R > 0 else { return nil }
        let dx = p.x - size.width / 2, dy = p.y - size.height / 2
        let r = hypot(dx, dy) / R
        var ang = atan2(dy, dx) * 180 / .pi + 90
        if ang < 0 { ang += 360 }
        let ring: Int
        if r >= Self.ring0.0 && r <= Self.ring0.1 { ring = 0 } else if r > Self.ring0.1 && r <= Self.ring1.1 { ring = 1 } else { return nil }
        return segs.first { $0.ring == ring && ang >= $0.start && ang < $0.end && !$0.filler }
    }

    func path(_ s: Seg, in size: CGSize) -> Path {
        let R = min(size.width, size.height) / 2
        let c = CGPoint(x: size.width / 2, y: size.height / 2)
        let (ri, ro) = s.ring == 0 ? Self.ring0 : Self.ring1
        let gap = min(0.6, (s.end - s.start) / 4)
        let a0 = Angle.degrees(s.start + gap - 90), a1 = Angle.degrees(max(s.start + gap, s.end - gap) - 90)
        var p = Path()
        p.addArc(center: c, radius: R * ro, startAngle: a0, endAngle: a1, clockwise: false)
        p.addArc(center: c, radius: R * ri, startAngle: a1, endAngle: a0, clockwise: true)
        p.closeSubpath()
        return p
    }

    var body: some View {
        let segs = segments
        let focusId = hover ?? pinned ?? last
        let focus = segs.first { $0.id == focusId }
        let action = segs.first { $0.id == (pinned ?? last) }
        HStack(alignment: .center, spacing: 28) {
            GeometryReader { geo in
                ZStack {
                    Canvas { ctx, size in
                        for s in segs {
                            let lit = focus == nil || s.id == focus?.id || s.parent == focus?.id || focus?.parent == s.id
                            ctx.opacity = lit ? 1 : 0.3
                            ctx.fill(path(s, in: size), with: .color(s.color))
                            if s.id == pinned {
                                ctx.opacity = 1
                                ctx.stroke(path(s, in: size), with: .color(.primary), lineWidth: 2)
                            }
                        }
                    }
                    centerLabel(focus).frame(width: min(geo.size.width, geo.size.height) * 0.62)
                }
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let p):
                        hover = hit(p, in: geo.size, segs)?.id
                        if let h = hover { last = h }
                    case .ended: hover = nil      // przypięty wybór zostaje
                    }
                }
                .onTapGesture(count: 2, coordinateSpace: .local) { p in
                    if let s = hit(p, in: geo.size, segs), s.isDir, let u = s.url { pinned = nil; hover = nil; vm.open(u) }
                }
                .onTapGesture(count: 1, coordinateSpace: .local) { p in
                    pinned = hit(p, in: geo.size, segs)?.id
                    last = pinned
                }
            }
            .frame(minWidth: 320, maxWidth: 520, minHeight: 320, maxHeight: 520)
            .aspectRatio(1, contentMode: .fit)

            VStack(alignment: .leading, spacing: 8) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(segs.filter { $0.ring == 0 }) { x in
                            HStack(spacing: 8) {
                                Circle().fill(x.color).frame(width: 10, height: 10)
                                Text(x.name).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Text(Fmt.bytes(x.size)).monospacedDigit().foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 3).padding(.horizontal, 8)
                            .background(action?.id == x.id || action?.parent == x.id ? Color.accentColor.opacity(0.15) : .clear, in: .rect(cornerRadius: 6))
                            .contentShape(Rectangle())
                            .onTapGesture(count: 2) { if x.isDir, let u = x.url { pinned = nil; vm.open(u) } }
                            .onTapGesture { pinned = x.id; last = x.id }
                        }
                    }
                }
                actionBar(action)
            }
            .frame(maxWidth: 360)
        }
        .padding(.horizontal, 24).padding(.bottom, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay { if vm.entries.isEmpty && !vm.computing { Text("Pusty folder lub brak dostępu.").foregroundStyle(.secondary) } }
        .onChange(of: vm.current) { _, _ in pinned = nil; hover = nil; last = nil }
    }

    @ViewBuilder
    func centerLabel(_ f: Seg?) -> some View {
        VStack(spacing: 4) {
            if let f {
                Text(f.name).font(.headline).lineLimit(2).multilineTextAlignment(.center)
                Text(Fmt.bytes(f.size)).font(.title2.bold()).monospacedDigit()
                Text(vm.total > 0 ? String(format: "%.1f%%", Double(f.size) / Double(vm.total) * 100) : "")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text(vm.current.lastPathComponent.isEmpty ? "/" : vm.current.lastPathComponent).font(.headline).lineLimit(1)
                Text(Fmt.bytes(vm.total)).font(.title2.bold()).monospacedDigit()
                if vm.computing { ProgressView().controlSize(.small) }
            }
        }
        .allowsHitTesting(false)
    }

    @ViewBuilder
    func actionBar(_ a: Seg?) -> some View {
        if let a, let u = a.url {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(nsImage: Icons.of(u.path)).resizable().frame(width: 18, height: 18)
                    Text(a.name).font(.callout.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text(Fmt.bytes(a.size)).monospacedDigit().foregroundStyle(.secondary)
                }
                HStack {
                    if a.isDir {
                        Button { pinned = nil; hover = nil; vm.open(u) } label: { Label("Otwórz tutaj", systemImage: "arrow.down.right.circle") }
                            .buttonStyle(.glassProminent)
                    }
                    Button("Pokaż w Finderze") { FS.reveal([u]) }
                    Button("Przenieś do Kosza…") { toTrash = SpaceEntry(url: u, isDir: a.isDir, size: a.size) }.disabled(FS.isProtected(u))
                }
                .controlSize(.small)
            }
            .padding(10)
            .glassEffect(.regular, in: .rect(cornerRadius: 12))
        } else {
            Text("Najedź na wykres, kliknij, aby wybrać, dwuklik – wejdź do folderu.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
