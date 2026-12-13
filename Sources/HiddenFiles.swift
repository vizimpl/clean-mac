import SwiftUI
import AppKit

/// Ukryte pliki i foldery (zaczynające się od kropki lub z flagą „ukryty”) – podgląd i porządki, jak Funter.
struct HiddenItem: Identifiable, Hashable {
    var id: URL { url }
    let url: URL
    let isDir: Bool
    var size: Int64
    let modified: Date?
    var name: String { url.lastPathComponent }

    /// Pliki konfiguracyjne i dane, których usunięcie psuje programy lub dostęp (klucze SSH, ustawienia powłoki…).
    static let important: Set<String> = [
        ".ssh", ".gnupg", ".zshrc", ".zprofile", ".zshenv", ".bashrc", ".bash_profile", ".profile", ".gitconfig",
        ".git", ".config", ".local", ".docker", ".kube", ".aws", ".azure", ".gcloud", ".npmrc", ".netrc", ".env",
        ".Trash", ".vscode", ".cursor", ".claude", ".oh-my-zsh", ".nvm", ".pyenv", ".rbenv", ".cargo", ".rustup",
        ".android", ".gradle", ".m2", ".password-store", ".keychain", ".VolumeIcon.icns", ".localized", ".CFUserTextEncoding",
    ]
    /// Foldery systemu i woluminów (Kosz, indeks Spotlight, dziennik zdarzeń…) – tylko podgląd, bez usuwania.
    static let system: Set<String> = [
        ".Trash", ".Trashes", ".Spotlight-V100", ".fseventsd", ".DocumentRevisions-V100", ".vol", ".file",
        ".TemporaryItems", ".MobileBackups", ".PKInstallSandboxManager", ".PKInstallSandboxManager-SystemSoftware",
    ]
    /// Śmieci, które system odtwarza sam lub które są zbędne poza dyskiem Maca.
    static func isJunk(_ name: String) -> Bool { name == ".DS_Store" || name.hasPrefix("._") }

    var isSystem: Bool { HiddenItem.system.contains(name) }
    var isImportant: Bool { HiddenItem.important.contains(name) || name.hasPrefix(".env") || name.hasSuffix("_history") }
    var isJunk: Bool { HiddenItem.isJunk(name) }
}

@MainActor
final class HiddenFilesVM: ObservableObject {
    @Published var root: URL = FS.home
    @Published var recursive = false
    @Published var items: [HiddenItem] = []
    @Published var scanning = false
    @Published var progress = 0
    @Published var selected: Set<URL> = []
    @Published var finderShowsHidden = HiddenFilesVM.readFinderFlag()
    @Published var message: String?
    private var flag = CancelFlag()

    static func readFinderFlag() -> Bool {
        let v = CFPreferencesCopyAppValue("AppleShowAllFiles" as CFString, "com.apple.finder" as CFString)
        if let b = v as? Bool { return b }
        if let s = v as? String { return ["1", "yes", "true"].contains(s.lowercased()) }
        return false
    }

    /// Przełącza widoczność ukrytych plików w Finderze (to samo co ⌘⇧. na stałe) i odświeża Findera.
    func setFinderShowsHidden(_ on: Bool) {
        Shell.run("/usr/bin/defaults", ["write", "com.apple.finder", "AppleShowAllFiles", "-bool", on ? "YES" : "NO"], timeout: 10)
        Shell.run("/usr/bin/killall", ["Finder"], timeout: 10)
        finderShowsHidden = HiddenFilesVM.readFinderFlag()
    }

    var total: Int64 { items.reduce(0) { $0 + $1.size } }
    var selectedItems: [HiddenItem] { items.filter { selected.contains($0.url) } }
    var trashable: [HiddenItem] { selectedItems.filter { !$0.isSystem } }

    func scan() {
        flag.cancel()
        let my = CancelFlag(); flag = my
        items = []; selected = []; progress = 0; scanning = true
        let root = root, recursive = recursive
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var found: [HiddenItem] = []
            var seen = 0
            let libPath = FS.lib("").standardizedFileURL.path
            // fts(3) zamiast FileManager – Foundation ukrywa pliki AppleDouble („._*”)
            guard let cRoot = strdup(root.path) else { return }
            defer { free(cRoot) }
            var paths: [UnsafeMutablePointer<CChar>?] = [cRoot, nil]
            if let fts = fts_open(&paths, FTS_PHYSICAL | FTS_NOCHDIR, nil) {
                defer { fts_close(fts) }
                while let ent = fts_read(fts) {
                    if my.isCancelled || found.count >= 20_000 { break }
                    let e = ent.pointee
                    let info = Int32(e.fts_info)
                    guard e.fts_level > 0, info != FTS_DP, info != FTS_DNR, info != FTS_ERR, info != FTS_NS,
                          let sp = e.fts_statp else { continue }
                    seen += 1
                    if seen % 2000 == 0 { let s = seen; DispatchQueue.main.async { if self?.flag === my { self?.progress = s } } }
                    let path = String(cString: e.fts_path)
                    let name = (path as NSString).lastPathComponent
                    let st = sp.pointee
                    let isDir = info == FTS_D
                    let hidden = name.hasPrefix(".") || (st.st_flags & UInt32(UF_HIDDEN)) != 0
                    if hidden {
                        let mod = Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec))
                        found.append(HiddenItem(url: URL(fileURLWithPath: path, isDirectory: isDir), isDir: isDir,
                                                size: isDir ? -1 : (info == FTS_F ? Int64(st.st_blocks) * 512 : 0), modified: mod))
                    }
                    guard isDir else { continue }
                    // nie schodzimy: do ukrytych folderów (liczone jako całość), poza 1. poziom bez „podfolderów”,
                    // do ~/Library (dane programów – można ją wybrać wprost) i do pakietów (.app, .photoslibrary…)
                    if hidden || !recursive || path == libPath
                        || (name.contains(".") && NSWorkspace.shared.isFilePackage(atPath: path)) {
                        fts_set(fts, ent, FTS_SKIP)
                    }
                }
            }
            // rozmiary folderów
            for i in found.indices where found[i].size < 0 {
                if my.isCancelled { break }
                found[i].size = FS.size(of: found[i].url) { my.isCancelled }
            }
            found.sort { $0.size > $1.size }
            DispatchQueue.main.async {
                guard let self, self.flag === my else { return }
                self.items = found; self.scanning = false
            }
        }
    }

    func stop() { flag.cancel(); scanning = false }

    func selectJunk() { selected = Set(items.filter { $0.isJunk }.map(\.url)) }

    /// Przenosi zaznaczone do Kosza (chronione ścieżki są pomijane).
    func trashSelected() {
        var ok = 0, fail = 0, bytes: Int64 = 0
        for it in trashable {
            if it.isSystem || FS.isProtected(it.url) { fail += 1; continue }
            do { try FS.trash(it.url); ok += 1; bytes += it.size } catch { fail += 1 }
        }
        items.removeAll { selected.contains($0.url) && !FileManager.default.fileExists(atPath: $0.url.path) }
        selected = []
        message = String(localized: "Przeniesiono do Kosza: \(ok) (\(Fmt.bytes(bytes)))") + (fail > 0 ? String(localized: " · nie udało się: \(fail)") : "")
    }
}

/// Flaga przerwania odczytywana z wątku w tle.
final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return value }
    func cancel() { lock.lock(); value = true; lock.unlock() }
}

struct HiddenFilesView: View {
    @ObservedObject var vm: HiddenFilesVM
    @Local private var confirm = false
    @Local private var filter = ""

    var shown: [HiddenItem] {
        filter.isEmpty ? vm.items : vm.items.filter { $0.url.path.localizedCaseInsensitiveContains(filter) }
    }

    var body: some View {
        VStack(spacing: 0) {
            PaneHeader(title: String(localized: "Ukryte pliki"),
                       subtitle: String(localized: "Pliki i foldery niewidoczne w Finderze – sprawdź, co zajmuje miejsce, usuń zbędne.")) {
                Toggle("Pokazuj ukryte pliki w Finderze", isOn: Binding(get: { vm.finderShowsHidden }, set: { vm.setFinderShowsHidden($0) }))
                    .toggleStyle(.switch)
                    .help(String(localized: "To samo co ⌘⇧. w Finderze, ale na stałe. Finder uruchomi się ponownie."))
            }
            HStack(spacing: 10) {
                Button { if let u = FolderPicker.choose() { vm.root = u } } label: {
                    Label(vm.root == FS.home ? String(localized: "Katalog domowy") : vm.root.lastPathComponent, systemImage: "folder")
                }
                Toggle("Także w podfolderach", isOn: $vm.recursive).toggleStyle(.checkbox)
                TextField("Filtruj nazwę lub ścieżkę", text: $filter).textFieldStyle(.roundedBorder).frame(maxWidth: 240)
                Spacer()
                if vm.scanning {
                    ProgressView().controlSize(.small)
                    if vm.progress > 0 { Text("Przejrzano \(vm.progress) elementów…").font(.caption).foregroundStyle(.secondary) }
                    Button("Zatrzymaj") { vm.stop() }
                } else {
                    Button { vm.scan() } label: { Label("Skanuj", systemImage: "eye") }.buttonStyle(.glassProminent)
                }
            }
            .padding(.horizontal, 24).padding(.bottom, 10)

            if vm.items.isEmpty && !vm.scanning {
                EmptyState(icon: "eye.slash", title: String(localized: "Ukryte pliki"),
                           text: String(localized: "Wybierz folder i kliknij „Skanuj”. Niczego nie usuwam bez Twojej decyzji.")) { vm.scan() }
                    .frame(maxHeight: .infinity)
            } else {
                Table(shown, selection: $vm.selected) {
                    TableColumn("Nazwa") { it in
                        HStack(spacing: 8) {
                            Image(nsImage: Icons.of(it.url.path)).resizable().frame(width: 18, height: 18)
                            Text(it.name).lineLimit(1)
                            if it.isSystem {
                                Text("systemowe").font(.caption2.bold()).padding(.horizontal, 6).padding(.vertical, 1)
                                    .background(.secondary.opacity(0.2), in: Capsule()).foregroundStyle(.secondary)
                                    .help(String(localized: "Kosz lub dane systemu (indeks Spotlight, dziennik zmian) – tylko do podglądu. Kosz opróżnisz w Sprzątaniu."))
                            } else if it.isImportant {
                                Text("ważne").font(.caption2.bold()).padding(.horizontal, 6).padding(.vertical, 1)
                                    .background(.orange.opacity(0.2), in: Capsule()).foregroundStyle(.orange)
                                    .help(String(localized: "Ustawienia lub dane programów (np. klucze SSH, konfiguracja powłoki). Usunięcie może zepsuć programy."))
                            } else if it.isJunk {
                                Text("zbędne").font(.caption2.bold()).padding(.horizontal, 6).padding(.vertical, 1)
                                    .background(.green.opacity(0.2), in: Capsule()).foregroundStyle(.green)
                                    .help(String(localized: "Plik pomocniczy Findera lub kopia metadanych – macOS odtworzy go w razie potrzeby."))
                            }
                        }
                    }
                    TableColumn("Lokalizacja") { it in
                        Text(it.url.deletingLastPathComponent().path.replacingOccurrences(of: FS.home.path, with: "~"))
                            .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                    }
                    TableColumn("Rozmiar") { it in Text(Fmt.bytes(it.size)).monospacedDigit() }.width(90)
                    TableColumn("Zmodyfikowano") { it in Text(Fmt.date(it.modified)).foregroundStyle(.secondary) }.width(110)
                }
                .contextMenu(forSelectionType: URL.self) { urls in
                    Button("Pokaż w Finderze") { FS.reveal(Array(urls)) }
                    Button("Przenieś do Kosza…") { vm.selected = urls; confirm = true }
                        .disabled(urls.isEmpty || vm.items.contains { urls.contains($0.url) && $0.isSystem })
                }
                .scrollContentBackground(.hidden)

                HStack {
                    Text("\(vm.items.count) ukrytych · \(Fmt.bytes(vm.total))").foregroundStyle(.secondary)
                    if let m = vm.message { Text(m).foregroundStyle(.secondary) }
                    Spacer()
                    Button("Zaznacz zbędne (.DS_Store, ._*)") { vm.selectJunk() }
                        .disabled(!vm.items.contains { $0.isJunk })
                    Button { confirm = true } label: { Label("Przenieś do Kosza…", systemImage: "trash") }
                        .disabled(vm.trashable.isEmpty)
                }
                .padding(.horizontal, 24).padding(.vertical, 12)
            }
        }
        .alert(confirmTitle, isPresented: $confirm) {
            Button("Przenieś", role: .destructive) { vm.trashSelected() }
            Button("Anuluj", role: .cancel) {}
        } message: { Text(confirmText) }
    }

    var confirmTitle: String {
        String(localized: "Przenieść do Kosza: \(vm.trashable.count) (\(Fmt.bytes(vm.trashable.reduce(0) { $0 + $1.size })))?")
    }

    var confirmText: String {
        let imp = vm.trashable.filter(\.isImportant)
        var t = String(localized: "Pliki trafią do Kosza – można je z niego przywrócić.")
        if !imp.isEmpty {
            t += String(localized: "\n\nUwaga – wśród nich są ważne pliki: \(imp.prefix(6).map(\.name).joined(separator: ", ")). Ich usunięcie może zepsuć programy (np. dostęp SSH, Git, ustawienia Terminala).")
        }
        return t
    }
}
