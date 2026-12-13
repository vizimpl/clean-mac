import SwiftUI
import AppKit
import CryptoKit

struct DupFile: Identifiable {
    let id = UUID()
    let url: URL
    let modified: Date?
    var selected: Bool
}

struct DupGroup: Identifiable {
    let id = UUID()
    let size: Int64
    var files: [DupFile]
    var wasted: Int64 { size * Int64(max(0, files.count - 1)) }
}

@MainActor
final class DuplicatesVM: ObservableObject {
    @Published var root: URL = FS.home
    @Published var minMB: Int = 1
    @Published var groups: [DupGroup] = []
    @Published var scanning = false
    @Published var phase = ""
    @Published var scannedOnce = false
    @Published var message: String?
    private var token = CancelToken()

    var wasted: Int64 { groups.reduce(0) { $0 + $1.wasted } }
    var selectedFiles: [DupFile] { groups.flatMap { $0.files.filter(\.selected) } }
    var selectedSize: Int64 { groups.reduce(0) { g, grp in g + grp.size * Int64(grp.files.filter(\.selected).count) } }

    func cancel() { token.cancelled = true; scanning = false }

    func scan() {
        token.cancelled = true
        let t = CancelToken()
        token = t
        scanning = true
        groups = []
        message = nil
        let root = self.root
        let minBytes = Int64(minMB) * 1_000_000
        let libPath = FS.lib("").path
        let setPhase: @Sendable (String) -> Void = { [weak self] s in
            DispatchQueue.main.async { if !t.cancelled { self?.phase = s } }
        }

        Task.detached(priority: .userInitiated) {
            // 1. grupowanie po rozmiarze
            let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey,
                                          .contentModificationDateKey, .fileResourceIdentifierKey]
            var bySize: [Int64: [(URL, Date?)]] = [:]
            var seenInodes = Set<NSObject>()
            var n = 0
            if let en = FS.fm.enumerator(at: root, includingPropertiesForKeys: keys, options: [.skipsPackageDescendants],
                                         errorHandler: { _, _ in true }) {
                while let u = en.nextObject() as? URL {
                    if t.cancelled { return }
                    n += 1
                    if n % 2000 == 0 { setPhase(String(localized: "Przeglądanie plików: \(n)")) }
                    guard let v = try? u.resourceValues(forKeys: Set(keys)) else { continue }
                    if v.isSymbolicLink == true { continue }
                    if v.isDirectory == true {
                        if u.lastPathComponent.hasPrefix(".") || u.path == libPath { en.skipDescendants() }
                        continue
                    }
                    guard v.isRegularFile == true, !u.lastPathComponent.hasPrefix("."),
                          let s = v.fileSize, Int64(s) >= minBytes else { continue }
                    if let rid = v.fileResourceIdentifier as? NSObject {
                        if seenInodes.contains(rid) { continue }  // twarde dowiązanie do tego samego pliku
                        seenInodes.insert(rid)
                    }
                    bySize[Int64(s), default: []].append((u, v.contentModificationDate))
                }
            }
            let candidates = bySize.filter { $0.value.count > 1 }
            // 2. skrót z początku pliku, 3. pełny SHA-256
            var result: [DupGroup] = []
            var done = 0
            for (size, files) in candidates {
                if t.cancelled { return }
                done += 1
                setPhase(String(localized: "Porównywanie zawartości: \(done) / \(candidates.count)"))
                var byHead: [String: [(URL, Date?)]] = [:]
                for f in files { if let h = Self.hash(f.0, limit: 65_536) { byHead[h, default: []].append(f) } }
                for (_, same) in byHead where same.count > 1 {
                    var byFull: [String: [(URL, Date?)]] = [:]
                    if size <= 65_536 {
                        byFull["x"] = same
                    } else {
                        for f in same { if let h = Self.hash(f.0, limit: nil) { byFull[h, default: []].append(f) } }
                    }
                    for (_, dup) in byFull where dup.count > 1 {
                        // zostaw najstarszy plik (oryginał), zaznacz pozostałe
                        let sorted = dup.sorted { ($0.1 ?? .distantFuture) < ($1.1 ?? .distantFuture) }
                        let files = sorted.enumerated().map { DupFile(url: $1.0, modified: $1.1, selected: $0 > 0) }
                        result.append(DupGroup(size: size, files: files))
                    }
                }
            }
            result.sort { $0.wasted > $1.wasted }
            let final = result
            DispatchQueue.main.async {
                guard self.token === t else { return }
                self.groups = final
                self.scanning = false
                self.scannedOnce = true
                self.phase = ""
            }
        }
    }

    nonisolated static func hash(_ u: URL, limit: Int?) -> String? {
        guard let h = try? FileHandle(forReadingFrom: u) else { return nil }
        defer { try? h.close() }
        var hasher = SHA256()
        var read = 0
        while true {
            let more: Bool = autoreleasepool {
                let want = limit.map { min($0 - read, 1 << 20) } ?? (1 << 20)
                guard want > 0, let d = try? h.read(upToCount: want), !d.isEmpty else { return false }
                hasher.update(data: d)
                read += d.count
                return true
            }
            if !more { break }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    func trashSelected() {
        var freed: Int64 = 0
        var failed = 0
        for gi in groups.indices {
            // zawsze zostaje co najmniej jedna kopia – jeśli zaznaczono wszystkie, najstarsza zostaje
            if groups[gi].files.allSatisfy(\.selected), !groups[gi].files.isEmpty { groups[gi].files[0].selected = false }
            for f in groups[gi].files where f.selected {
                if (try? FS.trash(f.url)) != nil { freed += groups[gi].size } else { failed += 1 }
            }
            groups[gi].files.removeAll { $0.selected && !FS.exists($0.url) }
        }
        groups.removeAll { $0.files.count < 2 }
        message = String(localized: "Przeniesiono do Kosza \(Fmt.bytes(freed))") + (failed > 0 ? String(localized: " · nie udało się: \(failed)") : "") + "."
    }
}

struct DuplicatesView: View {
    @EnvironmentObject var vm: DuplicatesVM
    @Local private var confirm = false

    var body: some View {
        VStack(spacing: 0) {
            PaneHeader(title: String(localized: "Duplikaty"), subtitle: String(localized: "Identyczne pliki (porównanie zawartości SHA-256), nie tylko nazwy.")) {
                if vm.scanning {
                    Button("Zatrzymaj") { vm.cancel() }.controlSize(.large)
                } else {
                    Button { vm.scan() } label: { Label("Szukaj duplikatów", systemImage: "magnifyingglass") }.controlSize(.large)
                }
            }
            HStack(spacing: 16) {
                FolderPicker(url: $vm.root)
                Picker("Pomiń mniejsze niż", selection: $vm.minMB) {
                    ForEach([0, 1, 10, 50, 100], id: \.self) { Text($0 == 0 ? "nic" : "\($0) MB").tag($0) }
                }.frame(width: 210)
                Spacer()
            }
            .padding(.horizontal, 20).padding(.bottom, 10)

            List {
                ForEach($vm.groups) { $g in
                    Section {
                        ForEach($g.files) { $f in
                            HStack(spacing: 8) {
                                Toggle("", isOn: $f.selected).labelsHidden().toggleStyle(.checkbox)
                                Image(nsImage: Icons.of(f.url.path)).resizable().frame(width: 18, height: 18)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(f.url.lastPathComponent).lineLimit(1)
                                    Text(f.url.deletingLastPathComponent().path.replacingOccurrences(of: FS.home.path, with: "~"))
                                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                                }
                                Spacer()
                                Text(Fmt.date(f.modified)).font(.caption).foregroundStyle(.secondary)
                            }
                            .contextMenu {
                                Button("Pokaż w Finderze") { FS.reveal([f.url]) }
                                Button("Otwórz") { NSWorkspace.shared.open(f.url) }
                            }
                        }
                    } header: {
                        HStack {
                            Text("\(g.files.count) kopie · \(Fmt.bytes(g.size)) każda")
                            Spacer()
                            Text("do odzyskania \(Fmt.bytes(g.wasted))")
                        }
                    }
                }
            }
            .overlay {
                if vm.scanning { ProgressView(vm.phase.isEmpty ? String(localized: "Szukanie…") : vm.phase) }
                else if vm.groups.isEmpty {
                    Text(vm.scannedOnce ? String(localized: "Nie znaleziono duplikatów.") : String(localized: "Wybierz folder (np. Pobrane, Dokumenty, Zdjęcia) i kliknij „Szukaj duplikatów”."))
                        .foregroundStyle(.secondary)
                }
            }
            Divider()
            HStack {
                if let m = vm.message { Text(m).foregroundStyle(.secondary) }
                else if !vm.groups.isEmpty { Text("\(vm.groups.count) grup · zbędne kopie: \(Fmt.bytes(vm.wasted))").foregroundStyle(.secondary) }
                Spacer()
                Text("Zaznaczono \(vm.selectedFiles.count) · \(Fmt.bytes(vm.selectedSize))")
                Button("Przenieś do Kosza") { confirm = true }
                    .buttonStyle(.glassProminent).tint(.red).disabled(vm.selectedFiles.isEmpty)
            }
            .padding(14)
        }
        .alert("Przenieść \(vm.selectedFiles.count) kopii do Kosza?", isPresented: $confirm) {
            Button("Przenieś", role: .destructive) { vm.trashSelected() }
            Button("Anuluj", role: .cancel) {}
        } message: {
            Text("Domyślnie zostaje najstarsza kopia z każdej grupy.")
        }
    }
}
