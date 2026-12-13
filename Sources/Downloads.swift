import SwiftUI
import AppKit

/// Porządki w Pobranych: pliki pogrupowane wg typu i wieku (jak „My Clutter” w CleanMyMac). Tylko do Kosza.
enum DLKind: String, CaseIterable, Identifiable {
    case installers, archives, images, video, audio, documents, folders, other
    var id: String { rawValue }

    var title: String {
        switch self {
        case .installers: String(localized: "Instalatory")
        case .archives: String(localized: "Archiwa")
        case .images: String(localized: "Obrazy")
        case .video: String(localized: "Wideo")
        case .audio: String(localized: "Audio")
        case .documents: String(localized: "Dokumenty")
        case .folders: String(localized: "Foldery")
        case .other: String(localized: "Inne")
        }
    }

    var icon: String {
        switch self {
        case .installers: "shippingbox"
        case .archives: "doc.zipper"
        case .images: "photo"
        case .video: "film"
        case .audio: "waveform"
        case .documents: "doc.text"
        case .folders: "folder"
        case .other: "questionmark.square.dashed"
        }
    }

    static func of(_ u: URL, isDir: Bool) -> DLKind {
        let e = u.pathExtension.lowercased()
        if ["dmg", "pkg", "mpkg", "iso", "xip", "ipsw", "app"].contains(e) { return .installers }
        if isDir { return .folders }
        if ["zip", "rar", "7z", "tar", "gz", "tgz", "bz2", "xz", "zst"].contains(e) { return .archives }
        if ["jpg", "jpeg", "png", "heic", "gif", "webp", "tif", "tiff", "bmp", "svg", "psd", "raw", "cr2", "cr3", "nef", "arw", "dng"].contains(e) { return .images }
        if ["mp4", "mov", "m4v", "mkv", "avi", "webm", "braw", "mxf"].contains(e) { return .video }
        if ["mp3", "m4a", "wav", "aiff", "aif", "flac", "ogg", "opus"].contains(e) { return .audio }
        if ["pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "odt", "ods", "pages", "numbers", "key", "txt", "rtf", "csv", "md", "epub"].contains(e) { return .documents }
        return .other
    }
}

struct DLItem: Identifiable, Hashable {
    var id: URL { url }
    let url: URL
    let kind: DLKind
    let size: Int64
    let added: Date?
    var name: String { url.lastPathComponent }
    var ageDays: Int { added.map { Int(Date().timeIntervalSince($0) / 86_400) } ?? 0 }
}

@MainActor
final class DownloadsVM: ObservableObject {
    @Published var items: [DLItem] = []
    @Published var scanning = false
    @Published var scanned = false
    @Published var kind: DLKind?
    @Published var minAge = 0                 // dni
    @Published var selected: Set<URL> = []
    @Published var message: String?

    var folder: URL = FS.h("Downloads")

    var shown: [DLItem] {
        items.filter { (kind == nil || $0.kind == kind) && $0.ageDays >= minAge }
    }

    func summary(_ k: DLKind) -> (Int, Int64) {
        let l = items.filter { $0.kind == k && $0.ageDays >= minAge }
        return (l.count, l.reduce(0) { $0 + $1.size })
    }

    var selectedItems: [DLItem] { items.filter { selected.contains($0.url) } }

    func scan() {
        scanning = true; message = nil
        let dir = folder
        Task.detached(priority: .userInitiated) {
            var out: [DLItem] = []
            let keys: Set<URLResourceKey> = [.addedToDirectoryDateKey, .creationDateKey, .isDirectoryKey, .isPackageKey]
            for u in FS.children(dir) where !u.lastPathComponent.hasPrefix(".") {
                let v = try? u.resourceValues(forKeys: keys)
                let isDir = v?.isDirectory == true && v?.isPackage != true
                out.append(DLItem(url: u, kind: DLKind.of(u, isDir: isDir),
                                  size: FS.size(of: u), added: v?.addedToDirectoryDate ?? v?.creationDate))
            }
            out.sort { $0.size > $1.size }
            let res = out
            await MainActor.run { self.items = res; self.scanning = false; self.scanned = true; self.selected = [] }
        }
    }

    func selectShown() { selected = Set(shown.map(\.url)) }

    func trashSelected() {
        var ok = 0, bytes: Int64 = 0, fail = 0
        for it in selectedItems {
            do { try FS.trash(it.url); ok += 1; bytes += it.size } catch { fail += 1 }
        }
        items.removeAll { selected.contains($0.url) && !FS.exists($0.url) }
        selected = []
        message = String(localized: "Przeniesiono do Kosza: \(ok) (\(Fmt.bytes(bytes)))") + (fail > 0 ? String(localized: " · nie udało się: \(fail)") : "")
    }
}

struct DownloadsView: View {
    @ObservedObject var vm: DownloadsVM
    @Local private var confirm = false

    var body: some View {
        VStack(spacing: 0) {
            PaneHeader(title: String(localized: "Pobrane"),
                       subtitle: String(localized: "Folder Pobrane pogrupowany wg typu i wieku – usuń stare instalatory, archiwa i pliki, których już nie potrzebujesz.")) {
                Button { vm.scan() } label: { Label(vm.scanned ? String(localized: "Skanuj ponownie") : String(localized: "Skanuj"), systemImage: "tray.and.arrow.down") }
                    .buttonStyle(.glassProminent).controlSize(.large).disabled(vm.scanning)
            }
            if vm.scanning {
                ProgressView().frame(maxHeight: .infinity)
            } else if !vm.scanned {
                EmptyState(icon: "tray.and.arrow.down", title: String(localized: "Pobrane"),
                           text: String(localized: "Kliknij „Skanuj”. Pliki trafią do Kosza dopiero po Twoim wyborze.")) { vm.scan() }
                    .frame(maxHeight: .infinity)
            } else {
                content
            }
        }
        .onAppear { if !vm.scanned && !vm.scanning { vm.scan() } }
        .alert(String(localized: "Przenieść do Kosza: \(vm.selectedItems.count) (\(Fmt.bytes(vm.selectedItems.reduce(0) { $0 + $1.size })))?"), isPresented: $confirm) {
            Button("Przenieś", role: .destructive) { vm.trashSelected() }
            Button("Anuluj", role: .cancel) {}
        } message: { Text("Pliki trafią do Kosza – można je z niego przywrócić.") }
    }

    var content: some View {
        VStack(spacing: 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    chip(nil, String(localized: "Wszystko"), "tray.full", vm.items.filter { $0.ageDays >= vm.minAge }.count,
                         vm.items.filter { $0.ageDays >= vm.minAge }.reduce(0) { $0 + $1.size })
                    ForEach(DLKind.allCases) { k in
                        let s = vm.summary(k)
                        if s.0 > 0 { chip(k, k.title, k.icon, s.0, s.1) }
                    }
                }
                .padding(.horizontal, 24)
            }
            HStack {
                Picker("Starsze niż", selection: $vm.minAge) {
                    Text("dowolnie").tag(0)
                    Text("30 dni").tag(30)
                    Text("90 dni").tag(90)
                    Text("180 dni").tag(180)
                    Text("roku").tag(365)
                }
                .frame(width: 220)
                Spacer()
                if let m = vm.message { Text(m).foregroundStyle(.secondary) }
            }
            .padding(.horizontal, 24)

            Table(vm.shown, selection: $vm.selected) {
                TableColumn("Nazwa") { it in
                    HStack(spacing: 8) {
                        Image(nsImage: Icons.of(it.url.path)).resizable().frame(width: 18, height: 18)
                        Text(it.name).lineLimit(1).truncationMode(.middle)
                    }
                }
                TableColumn("Typ") { it in Label(it.kind.title, systemImage: it.kind.icon).foregroundStyle(.secondary) }.width(120)
                TableColumn("Rozmiar") { it in Text(Fmt.bytes(it.size)).monospacedDigit() }.width(90)
                TableColumn("Dodano") { it in Text(Fmt.date(it.added)).foregroundStyle(.secondary) }.width(110)
            }
            .contextMenu(forSelectionType: URL.self) { urls in
                Button("Pokaż w Finderze") { FS.reveal(Array(urls)) }
                Button("Otwórz") { urls.forEach { NSWorkspace.shared.open($0) } }
                Button("Przenieś do Kosza…") { vm.selected = urls; confirm = true }
            }
            .scrollContentBackground(.hidden)

            HStack {
                Text("\(vm.shown.count) plików · \(Fmt.bytes(vm.shown.reduce(0) { $0 + $1.size }))").foregroundStyle(.secondary)
                Spacer()
                Button("Zaznacz widoczne") { vm.selectShown() }.disabled(vm.shown.isEmpty)
                Button { confirm = true } label: { Label("Przenieś do Kosza…", systemImage: "trash") }
                    .buttonStyle(.glassProminent).disabled(vm.selected.isEmpty)
            }
            .padding(.horizontal, 24).padding(.bottom, 12)
        }
    }

    func chip(_ k: DLKind?, _ title: String, _ icon: String, _ count: Int, _ size: Int64) -> some View {
        Button { vm.kind = k } label: {
            HStack(spacing: 8) {
                Image(systemName: icon).font(.title3)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.callout.weight(.semibold))
                    Text("\(count) · \(Fmt.bytes(size))").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .glassEffect(vm.kind == k ? .regular.tint(.accentColor.opacity(0.35)) : .regular, in: .rect(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}
