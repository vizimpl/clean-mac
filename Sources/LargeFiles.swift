import SwiftUI
import AppKit

struct FileEntry: Identifiable, Hashable {
    let id = UUID()
    let url: URL
    let size: Int64
    let modified: Date?
    let accessed: Date?
    let isPackage: Bool
    var name: String { url.lastPathComponent }
    var location: String { url.deletingLastPathComponent().path.replacingOccurrences(of: FS.home.path, with: "~") }
    var modSort: Date { modified ?? .distantPast }
    var accSort: Date { accessed ?? .distantPast }
}

@MainActor
final class LargeFilesVM: ObservableObject {
    @Published var root: URL = FS.home
    @Published var minMB: Int = 200
    @Published var unusedDays: Int = 0
    @Published var includeLibrary = false
    @Published var files: [FileEntry] = []
    @Published var scanning = false
    @Published var scanned = 0
    @Published var message: String?
    private var token = CancelToken()

    func cancel() { token.cancelled = true }

    func scan() {
        token.cancelled = true
        let t = CancelToken()
        token = t
        scanning = true
        files = []
        scanned = 0
        message = nil
        let root = self.root
        let minBytes = Int64(minMB) * 1_000_000
        let incLib = includeLibrary
        let cutoff: Date? = unusedDays > 0 ? Date().addingTimeInterval(-Double(unusedDays) * 86_400) : nil
        let libPath = FS.lib("").standardizedFileURL.path
        let trashPath = FS.h(".Trash").path

        Task.detached(priority: .userInitiated) {
            let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .isPackageKey, .isSymbolicLinkKey,
                                          .totalFileAllocatedSizeKey, .fileAllocatedSizeKey,
                                          .contentModificationDateKey, .contentAccessDateKey]
            var found: [FileEntry] = []
            var n = 0
            if let en = FS.fm.enumerator(at: root, includingPropertiesForKeys: keys, options: [.skipsPackageDescendants],
                                         errorHandler: { _, _ in true }) {
                while let u = en.nextObject() as? URL {
                    if t.cancelled { break }
                    n += 1
                    if n % 3000 == 0 {
                        let c = n, snap = found
                        DispatchQueue.main.async { if !t.cancelled { self.scanned = c; self.files = snap } }
                    }
                    guard let v = try? u.resourceValues(forKeys: Set(keys)) else { continue }
                    if v.isSymbolicLink == true { continue }
                    let name = u.lastPathComponent
                    if v.isDirectory == true {
                        let p = u.path
                        if name.hasPrefix(".") || p == trashPath || (!incLib && p == libPath) || p.hasPrefix("/System") {
                            en.skipDescendants()
                            continue
                        }
                        guard v.isPackage == true else { continue }
                        let s = FS.size(of: u) { t.cancelled }
                        if s >= minBytes, Self.matches(v, cutoff) {
                            found.append(FileEntry(url: u, size: s, modified: v.contentModificationDate,
                                                   accessed: v.contentAccessDate, isPackage: true))
                        }
                        continue
                    }
                    if name.hasPrefix(".") { continue }
                    let s = Int64(v.totalFileAllocatedSize ?? v.fileAllocatedSize ?? 0)
                    if s >= minBytes, Self.matches(v, cutoff) {
                        found.append(FileEntry(url: u, size: s, modified: v.contentModificationDate,
                                               accessed: v.contentAccessDate, isPackage: false))
                    }
                }
            }
            let result = found.sorted { $0.size > $1.size }
            let count = n
            DispatchQueue.main.async {
                guard !t.cancelled || self.token === t else { return }
                self.files = result
                self.scanned = count
                self.scanning = false
            }
        }
    }

    nonisolated static func matches(_ v: URLResourceValues, _ cutoff: Date?) -> Bool {
        guard let cutoff else { return true }
        let last = max(v.contentModificationDate ?? .distantPast, v.contentAccessDate ?? .distantPast)
        return last < cutoff
    }

    /// Usuwa lokalną kopię pliku z iCloud Drive – plik zostaje w chmurze i pobierze się przy otwarciu.
    func evict(_ ids: Set<FileEntry.ID>) {
        var freed: Int64 = 0, n = 0
        for f in files where ids.contains(f.id) {
            // tylko pliki, które są już w całości w iCloud – inaczej można stracić jedyną kopię
            let v = try? f.url.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemIsUploadedKey])
            guard v?.isUbiquitousItem == true, v?.ubiquitousItemIsUploaded == true else { continue }
            if (try? FS.fm.evictUbiquitousItem(at: f.url)) != nil { freed += f.size; n += 1 }
        }
        files.removeAll { ids.contains($0.id) && FS.fileSize($0.url) == 0 }
        message = n > 0 ? String(localized: "Zwolniono \(Fmt.bytes(freed)) – \(n) plików zostaje tylko w iCloud.") : String(localized: "Te pliki nie są w iCloud Drive.")
    }

    /// Usuwa trwale, z pominięciem Kosza.
    func deletePermanently(_ ids: Set<FileEntry.ID>) {
        var freed: Int64 = 0, failed = 0
        for f in files where ids.contains(f.id) {
            if (try? FS.removeConfirmed(f.url)) != nil { freed += f.size } else { failed += 1 }
        }
        files.removeAll { ids.contains($0.id) && !FS.exists($0.url) }
        Prefs.totalFreed += freed
        message = String(localized: "Usunięto trwale \(Fmt.bytes(freed))") + (failed > 0 ? String(localized: " · nie udało się: \(failed)") : "") + "."
    }

    static func isInCloud(_ u: URL) -> Bool {
        (try? u.resourceValues(forKeys: [.isUbiquitousItemKey]))?.isUbiquitousItem == true
    }

    func trash(_ ids: Set<FileEntry.ID>) {
        let items = files.filter { ids.contains($0.id) }
        var freed: Int64 = 0
        var failed = 0
        for f in items {
            if (try? FS.trash(f.url)) != nil { freed += f.size } else { failed += 1 }
        }
        files.removeAll { ids.contains($0.id) && !FS.exists($0.url) }
        message = String(localized: "Przeniesiono do Kosza: \(Fmt.bytes(freed))") + (failed > 0 ? String(localized: " · nie udało się: \(failed)") : "")
            + String(localized: ". Opróżnij Kosz, by odzyskać miejsce.")
    }
}

struct LargeFilesView: View {
    @EnvironmentObject var vm: LargeFilesVM
    @Local private var selection = Set<FileEntry.ID>()
    @Local private var sortOrder = [KeyPathComparator(\FileEntry.size, order: .reverse)]
    @Local private var confirm = false
    @Local private var confirmPermanent = false

    var selectedSize: Int64 { vm.files.filter { selection.contains($0.id) }.reduce(0) { $0 + $1.size } }

    var body: some View {
        VStack(spacing: 0) {
            PaneHeader(title: String(localized: "Duże i stare pliki"), subtitle: String(localized: "Największe pliki w wybranym folderze – zdecyduj, czego już nie potrzebujesz.")) {
                if vm.scanning {
                    Button("Zatrzymaj") { vm.cancel(); vm.scanning = false }.controlSize(.large)
                } else {
                    Button { vm.scan() } label: { Label("Skanuj", systemImage: "magnifyingglass") }.controlSize(.large)
                }
            }

            HStack(spacing: 16) {
                FolderPicker(url: $vm.root)
                Picker("Większe niż", selection: $vm.minMB) {
                    ForEach([50, 100, 200, 500, 1000, 5000], id: \.self) { Text($0 >= 1000 ? "\($0 / 1000) GB" : "\($0) MB").tag($0) }
                }.frame(width: 170)
                Picker("Nieużywane od", selection: $vm.unusedDays) {
                    Text("dowolnie").tag(0)
                    Text("1 miesiąca").tag(30)
                    Text("3 miesięcy").tag(90)
                    Text("6 miesięcy").tag(180)
                    Text("roku").tag(365)
                }.frame(width: 210)
                Toggle("Uwzględnij Bibliotekę", isOn: $vm.includeLibrary)
                Spacer()
            }
            .padding(.horizontal, 20).padding(.bottom, 10)

            Table(vm.files, selection: $selection, sortOrder: $sortOrder) {
                TableColumn("Nazwa", value: \.name) { f in
                    HStack(spacing: 8) {
                        Image(nsImage: Icons.of(f.url.path)).resizable().frame(width: 18, height: 18)
                        Text(f.name).lineLimit(1).truncationMode(.middle)
                    }
                }
                .width(min: 200, ideal: 300)
                TableColumn("Rozmiar", value: \.size) { f in
                    Text(Fmt.bytes(f.size)).monospacedDigit()
                }
                .width(90)
                TableColumn("Zmodyfikowano", value: \.modSort) { f in Text(Fmt.date(f.modified)) }.width(110)
                TableColumn("Ostatnio otwarty", value: \.accSort) { f in Text(Fmt.date(f.accessed)) }.width(110)
                TableColumn("Lokalizacja", value: \.location) { f in
                    Text(f.location).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                }
            }
            .onChange(of: sortOrder) { _, o in vm.files.sort(using: o) }
            .contextMenu(forSelectionType: FileEntry.ID.self) { ids in
                Button("Pokaż w Finderze") { FS.reveal(vm.files.filter { ids.contains($0.id) }.map(\.url)) }
                Button("Otwórz") { vm.files.filter { ids.contains($0.id) }.forEach { NSWorkspace.shared.open($0.url) } }
                Divider()
                Button("Przenieś do Kosza") { selection = ids; confirm = true }
                Button("Usuń trwale (z pominięciem Kosza)…") { selection = ids; confirmPermanent = true }
                if vm.files.contains(where: { ids.contains($0.id) && LargeFilesVM.isInCloud($0.url) }) {
                    Divider()
                    Button("Usuń lokalną kopię (zostaw w iCloud)") { vm.evict(ids) }
                }
            } primaryAction: { ids in
                FS.reveal(vm.files.filter { ids.contains($0.id) }.map(\.url))
            }
            .overlay {
                if vm.files.isEmpty && !vm.scanning {
                    Text(vm.scanned > 0 ? String(localized: "Nie znaleziono plików spełniających kryteria.") : String(localized: "Wybierz kryteria i kliknij „Skanuj”."))
                        .foregroundStyle(.secondary)
                }
            }

            Divider()
            HStack(spacing: 12) {
                if vm.scanning {
                    ProgressView().controlSize(.small)
                    Text("Przejrzano \(vm.scanned) elementów…").foregroundStyle(.secondary)
                } else if let m = vm.message {
                    Text(m).foregroundStyle(.secondary)
                } else {
                    Text("\(vm.files.count) plików · \(Fmt.bytes(vm.files.reduce(0) { $0 + $1.size }))").foregroundStyle(.secondary)
                }
                Spacer()
                if !selection.isEmpty { Text("Zaznaczono \(selection.count) · \(Fmt.bytes(selectedSize))") }
                Button("Pokaż w Finderze") { FS.reveal(vm.files.filter { selection.contains($0.id) }.map(\.url)) }
                    .disabled(selection.isEmpty)
                Button("Przenieś do Kosza") { confirm = true }
                    .buttonStyle(.glassProminent).tint(.red)
                    .disabled(selection.isEmpty)
            }
            .padding(14)
        }
        .alert("Usunąć trwale \(selection.count) elementów?", isPresented: $confirmPermanent) {
            Button("Usuń trwale", role: .destructive) { vm.deletePermanently(selection); selection = [] }
            Button("Anuluj", role: .cancel) {}
        } message: {
            let names = vm.files.filter { selection.contains($0.id) }.prefix(5).map { $0.url.lastPathComponent }
            Text(String(localized: "Łącznie \(Fmt.bytes(selectedSize)):\n") + names.joined(separator: "\n") + (selection.count > 5 ? "\n…" : "")
                 + String(localized: "\n\nTej operacji NIE da się cofnąć – pliki nie trafią do Kosza. Jeśli masz wątpliwości, wybierz „Przenieś do Kosza”."))
        }
        .alert("Przenieść \(selection.count) elementów do Kosza?", isPresented: $confirm) {
            Button("Przenieś do Kosza", role: .destructive) { vm.trash(selection); selection = [] }
            Button("Anuluj", role: .cancel) {}
        } message: {
            Text("Łącznie \(Fmt.bytes(selectedSize)). Możesz je jeszcze odzyskać z Kosza.")
        }
    }
}
