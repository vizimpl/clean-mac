import SwiftUI
import AppKit

/// Chmura: pliki iCloud Drive / Dropbox / OneDrive / Google Drive pobrane na dysk. „Zwolnij” usuwa tylko
/// lokalną kopię (evictUbiquitousItem) – plik zostaje w chmurze i pobierze się ponownie po otwarciu.
struct CloudFile: Identifiable, Hashable {
    var id: URL { url }
    let url: URL
    let provider: String
    let size: Int64
    let modified: Date?
    var name: String { url.lastPathComponent }
}

struct CloudProvider: Identifiable, Hashable {
    var id: URL { root }
    let root: URL
    let name: String
    var local: Int64 = 0
    var localCount = 0
    var cloudOnly = 0
}

enum Cloud {
    static let datalessFlag: UInt32 = 0x40000000    // SF_DATALESS – plik tylko w chmurze

    static func roots(home: URL = FS.home) -> [CloudProvider] {
        var out: [CloudProvider] = []
        let icloud = home.appendingPathComponent("Library/Mobile Documents")
        if FS.isDir(icloud) { out.append(CloudProvider(root: icloud, name: "iCloud Drive")) }
        for d in FS.children(home.appendingPathComponent("Library/CloudStorage")) where FS.isDir(d) && !FS.isSymlink(d) {
            out.append(CloudProvider(root: d, name: displayName(d.lastPathComponent)))
        }
        return out
    }

    /// „GoogleDrive-jan@x.pl” → „Google Drive (jan@x.pl)”, „OneDrive-Osobisty” → „OneDrive (Osobisty)”
    static func displayName(_ folder: String) -> String {
        let parts = folder.split(separator: "-", maxSplits: 1).map(String.init)
        let known = ["GoogleDrive": "Google Drive", "OneDrive": "OneDrive", "Dropbox": "Dropbox", "Box": "Box", "pCloud": "pCloud"]
        let base = known[parts[0]] ?? parts[0]
        return parts.count > 1 ? "\(base) (\(parts[1]))" : base
    }

    /// Lokalnie pobrane pliki w folderze dostawcy (fts – szybkie, bez otwierania plików).
    static func scan(_ p: CloudProvider, cancelled: () -> Bool = { false }) -> (CloudProvider, [CloudFile]) {
        var prov = p
        var files: [CloudFile] = []
        guard let root = strdup(p.root.path) else { return (prov, []) }
        defer { free(root) }
        var paths: [UnsafeMutablePointer<CChar>?] = [root, nil]
        guard let fts = fts_open(&paths, FTS_PHYSICAL | FTS_NOCHDIR, nil) else { return (prov, []) }
        defer { fts_close(fts) }
        var n = 0
        while let ent = fts_read(fts) {
            n += 1
            if n % 4000 == 0 && cancelled() { break }
            let info = Int32(ent.pointee.fts_info)
            guard info == FTS_F, let sp = ent.pointee.fts_statp else { continue }
            let st = sp.pointee
            let path = String(cString: ent.pointee.fts_path)
            if (path as NSString).lastPathComponent.hasPrefix(".") { continue }
            if st.st_flags & datalessFlag != 0 { prov.cloudOnly += 1; continue }
            let bytes = Int64(st.st_blocks) * 512
            guard bytes > 0 else { continue }
            prov.local += bytes
            prov.localCount += 1
            files.append(CloudFile(url: URL(fileURLWithPath: path), provider: p.name, size: bytes,
                                   modified: Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec))))
        }
        return (prov, files)
    }

    enum EvictResult { case ok, notSynced, refused(String) }

    /// Zwalnia lokalną kopię tylko pliku zsynchronizowanego z chmurą.
    static func evict(_ u: URL) -> EvictResult {
        let v = try? u.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemIsUploadedKey, .ubiquitousItemIsUploadingKey])
        guard v?.isUbiquitousItem == true, v?.ubiquitousItemIsUploaded != false, v?.ubiquitousItemIsUploading != true else { return .notSynced }
        do { try FileManager.default.evictUbiquitousItem(at: u); return .ok }
        catch { return .refused(((error as NSError).userInfo[NSUnderlyingErrorKey] as? NSError)?.localizedDescription ?? error.localizedDescription) }
    }
}

@MainActor
final class CloudVM: ObservableObject {
    @Published var providers: [CloudProvider] = []
    @Published var files: [CloudFile] = []
    @Published var scanning = false
    @Published var scanned = false
    @Published var provider: String?
    @Published var minSize: Int64 = 10_000_000
    @Published var selected: Set<URL> = []
    @Published var message: String?
    @Published var working = false
    private var token = CancelToken()

    var shown: [CloudFile] { files.filter { (provider == nil || $0.provider == provider) && $0.size >= minSize } }
    var selectedFiles: [CloudFile] { files.filter { selected.contains($0.url) } }
    var totalLocal: Int64 { providers.reduce(0) { $0 + $1.local } }

    func scan() {
        token.cancelled = true
        let t = CancelToken(); token = t
        scanning = true; message = nil; selected = []
        let roots = Cloud.roots()
        Task.detached(priority: .userInitiated) {
            var provs: [CloudProvider] = [], all: [CloudFile] = []
            for r in roots {
                let (p, f) = Cloud.scan(r) { t.cancelled }
                provs.append(p); all += f
            }
            all.sort { $0.size > $1.size }
            let (pp, ff) = (provs, all)
            await MainActor.run {
                guard self.token === t else { return }
                self.providers = pp; self.files = ff; self.scanning = false; self.scanned = true
            }
        }
    }

    func selectShown() { selected = Set(shown.map(\.url)) }

    func evictSelected() {
        let list = selectedFiles
        working = true
        Task.detached(priority: .userInitiated) {
            var ok = 0, bytes: Int64 = 0, notSynced = 0, refused = 0
            var done: Set<URL> = []
            for f in list {
                switch Cloud.evict(f.url) {
                case .ok: ok += 1; bytes += f.size; done.insert(f.url)
                case .notSynced: notSynced += 1
                case .refused: refused += 1
                }
            }
            let (o, b, n, r, d) = (ok, bytes, notSynced, refused, done)
            await MainActor.run {
                self.files.removeAll { d.contains($0.url) }
                self.selected.subtract(d)
                for i in self.providers.indices {
                    let freed = list.filter { d.contains($0.url) && $0.provider == self.providers[i].name }
                    self.providers[i].local -= freed.reduce(0) { $0 + $1.size }
                    self.providers[i].localCount -= freed.count
                    self.providers[i].cloudOnly += freed.count
                }
                var m = String(localized: "Zwolniono lokalne kopie: \(o) (\(Fmt.bytes(b))). Pliki zostały w chmurze.")
                if n > 0 { m += " " + String(localized: "Pominięto niezsynchronizowane: \(n).") }
                if r > 0 { m += " " + String(localized: "Dostawca odmówił (np. plik przypięty „Zawsze na tym urządzeniu”): \(r).") }
                self.message = m
                self.working = false
            }
        }
    }
}

struct CloudView: View {
    @ObservedObject var vm: CloudVM
    @Local private var confirm = false

    var body: some View {
        VStack(spacing: 0) {
            PaneHeader(title: String(localized: "Chmura"), subtitle: String(localized: "Pliki z iCloud Drive, Dropbox, OneDrive i Google Drive pobrane na dysk. Zwolnij lokalne kopie – pliki zostaną w chmurze.")) {
                Button { vm.scan() } label: { Label("Skanuj", systemImage: "magnifyingglass") }
                    .buttonStyle(.glassProminent).controlSize(.large).disabled(vm.scanning)
            }
            if vm.scanned {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        chip(nil, String(localized: "Wszystko"), vm.totalLocal, vm.files.count)
                        ForEach(vm.providers) { p in chip(p.name, p.name, p.local, p.localCount) }
                    }
                    .padding(.horizontal, 20)
                }
                .padding(.bottom, 8)
                HStack {
                    Picker("Minimalny rozmiar", selection: $vm.minSize) {
                        Text("Wszystkie").tag(Int64(0))
                        Text("1 MB").tag(Int64(1_000_000))
                        Text("10 MB").tag(Int64(10_000_000))
                        Text("100 MB").tag(Int64(100_000_000))
                    }
                    .frame(width: 260)
                    Spacer()
                    Text(String(localized: "Tylko w chmurze: \(vm.providers.reduce(0) { $0 + $1.cloudOnly })"))
                        .font(.caption).foregroundStyle(.secondary)
                    Button("Zaznacz widoczne") { vm.selectShown() }.disabled(vm.shown.isEmpty)
                }
                .padding(.horizontal, 20).padding(.bottom, 8)
            }
            Table(vm.shown, selection: $vm.selected) {
                TableColumn("Nazwa") { f in
                    HStack(spacing: 8) {
                        Image(nsImage: Icons.of(f.url.path)).resizable().frame(width: 18, height: 18)
                        Text(f.name).lineLimit(1).truncationMode(.middle)
                    }
                }
                TableColumn("Usługa") { f in Text(f.provider).foregroundStyle(.secondary).lineLimit(1) }.width(min: 90, ideal: 150)
                TableColumn("Zmieniono") { f in Text(Fmt.date(f.modified)).foregroundStyle(.secondary) }.width(110)
                TableColumn("Rozmiar") { f in Text(Fmt.bytes(f.size)).monospacedDigit() }.width(90)
            }
            .contextMenu(forSelectionType: URL.self) { s in
                Button("Pokaż w Finderze") { FS.reveal(Array(s)) }
            }
            .overlay {
                if vm.scanning { ProgressView("Skanowanie folderów chmury…") }
                else if !vm.scanned { Text("Kliknij „Skanuj”. Nic nie zostanie usunięte z chmury.").foregroundStyle(.secondary) }
                else if vm.providers.isEmpty { Text("Nie znaleziono folderów iCloud Drive ani usług chmurowych.").foregroundStyle(.secondary) }
                else if vm.shown.isEmpty { Text("Brak lokalnych kopii do zwolnienia.").foregroundStyle(.secondary) }
            }
            Divider()
            HStack {
                if let m = vm.message { Text(m).foregroundStyle(.secondary).lineLimit(2) }
                Spacer()
                Text("Zaznaczono \(vm.selected.count) · \(Fmt.bytes(vm.selectedFiles.reduce(0) { $0 + $1.size }))")
                Button("Zwolnij lokalne kopie") { confirm = true }
                    .buttonStyle(.glassProminent).disabled(vm.selected.isEmpty || vm.working)
            }
            .padding(14)
        }
        .alert("Zwolnić lokalne kopie \(vm.selected.count) plików?", isPresented: $confirm) {
            Button("Zwolnij") { vm.evictSelected() }
            Button("Anuluj", role: .cancel) {}
        } message: {
            Text("Pliki zostaną w chmurze i będą widoczne w Finderze. Pobiorą się ponownie po otwarciu (potrzebny internet). Pliki jeszcze niewysłane do chmury są pomijane.")
        }
    }

    func chip(_ key: String?, _ title: String, _ size: Int64, _ count: Int) -> some View {
        Button { vm.provider = key } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout.weight(.semibold)).lineLimit(1)
                Text("\(count) · \(Fmt.bytes(size))").font(.caption).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12).padding(.vertical, 7)
        }
        .buttonStyle(.plain)
        .glassEffect(vm.provider == key ? .regular.tint(.accentColor.opacity(0.35)).interactive() : .regular.interactive(), in: .rect(cornerRadius: 12))
    }
}
