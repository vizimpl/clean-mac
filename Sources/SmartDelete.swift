import SwiftUI
import AppKit

/// Gdy użytkownik wyrzuci aplikację do Kosza (Finder, Launchpad), proponujemy usunięcie jej resztek –
/// jak „Smart Delete” w App Cleaner i Lemon. Działa, gdy program jest uruchomiony (np. w pasku menu).
@MainActor
final class TrashWatcher {
    static let shared = TrashWatcher()
    static let enabledKey = "smartDelete"
    static let ignoreKey = "smartDeleteIgnore"

    private var source: DispatchSourceFileSystemObject?
    private var known = Set<String>()
    private var suppressed = Set<String>()       // aplikacje usuwane przez nasz Deinstalator
    private var pending: DispatchWorkItem?
    private var panel: NSPanel?

    var enabled: Bool { UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true }

    /// Uruchamia obserwację ~/.Trash (wymaga Pełnego dostępu do dysku). Bezpieczne do wielokrotnego wywołania.
    func start() {
        guard source == nil, enabled else { return }
        let path = FS.h(".Trash").path
        let fd = open(path, O_EVTONLY)
        guard fd >= 0 else { return }
        known = Set(trashedApps().map(\.path))
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .link], queue: .main)
        src.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.changed() }
        }
        src.setCancelHandler { close(fd) }
        src.resume()
        source = src
    }

    func stop() { source?.cancel(); source = nil }

    /// Deinstalator sam usuwa resztki – nie pytamy drugi raz.
    func suppress(_ bundleId: String) { suppressed.insert(bundleId.lowercased()) }

    private func trashedApps() -> [URL] { FS.children(FS.h(".Trash")).filter { $0.pathExtension == "app" } }

    private func changed() {
        pending?.cancel()
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.check() } }
        pending = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: w)   // Finder kopiuje chwilę
    }

    private func check() {
        guard enabled else { return }
        let now = trashedApps()
        let fresh = now.filter { !known.contains($0.path) }
        known = Set(now.map(\.path))
        guard let appURL = fresh.first, panel == nil else { return }
        let ignore = Set(UserDefaults.standard.stringArray(forKey: Self.ignoreKey) ?? [])
        guard let info = UninstallerVM.info(appURL), !info.bundleId.isEmpty,
              !suppressed.contains(info.bundleId.lowercased()), !ignore.contains(info.bundleId) else { return }
        Task.detached(priority: .userInitiated) {
            // aktualizacja (Sparkle przenosi starą wersję do Kosza) – aplikacja nadal jest zainstalowana
            if Self.stillInstalled(info.bundleId) { return }
            var items = Leftovers.find(for: info)
            items.removeAll { $0.url.path.contains("/.Trash/") }
            for i in items.indices { items[i].selected = items[i].risk == nil }
            let total = items.reduce(0) { $0 + $1.size }
            guard !items.isEmpty, total > 0 else { return }
            let found = items
            await MainActor.run { self.show(info, found) }
        }
    }

    nonisolated static func stillInstalled(_ id: String) -> Bool {
        if NSWorkspace.shared.urlsForApplications(withBundleIdentifier: id).contains(where: { !$0.path.contains("/.Trash/") }) { return true }
        let r = Shell.run("/usr/bin/mdfind", ["kMDItemCFBundleIdentifier == '\(id.replacingOccurrences(of: "'", with: ""))'"], timeout: 10)
        return r.out.split(separator: "\n").contains { $0.hasSuffix(".app") && !$0.contains("/.Trash/") }
    }

    private func show(_ app: AppInfo, _ items: [CleanItem]) {
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 560, height: 460),
                        styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        p.titlebarAppearsTransparent = true
        p.title = kAppName
        p.level = .floating
        p.isReleasedWhenClosed = false
        p.contentView = NSHostingView(rootView: LeftoversPrompt(app: app, items: items) { [weak self] in
            self?.panel?.close(); self?.panel = nil
        }.environment(\.locale, AppLanguage.locale))
        p.center()
        panel = p
        NSApp.activate(ignoringOtherApps: true)
        p.makeKeyAndOrderFront(nil)
    }
}

struct LeftoversPrompt: View {
    let app: AppInfo
    @Local var items: [CleanItem]
    let close: () -> Void
    @Local private var done: String?

    init(app: AppInfo, items: [CleanItem], close: @escaping () -> Void) {
        self.app = app; self._items = Local(initialValue: items); self.close = close
    }

    var selectedSize: Int64 { items.filter(\.selected).reduce(0) { $0 + $1.size } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                Image(nsImage: Icons.of(app.url.path)).resizable().frame(width: 56, height: 56)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Usunięto „\(app.name)”").font(.title2.bold())
                    Text("Aplikacja zostawiła \(items.count) plików (\(Fmt.bytes(items.reduce(0) { $0 + $1.size }))). Przenieść je też do Kosza?")
                        .foregroundStyle(.secondary)
                }
            }
            List {
                ForEach($items) { $it in
                    HStack(alignment: .top) {
                        Toggle(isOn: $it.selected) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(it.name).lineLimit(1)
                                Text(it.note ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                if let r = it.risk { RiskLabel(text: r) }
                            }
                        }
                        .toggleStyle(.checkbox)
                        Spacer()
                        Text(Fmt.bytes(it.size)).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .frame(minHeight: 200)
            if let done { Text(done).foregroundStyle(.secondary) }
            HStack {
                Button("Nie pytaj o tę aplikację") {
                    var l = UserDefaults.standard.stringArray(forKey: TrashWatcher.ignoreKey) ?? []
                    l.append(app.bundleId)
                    UserDefaults.standard.set(l, forKey: TrashWatcher.ignoreKey)
                    close()
                }
                Spacer()
                Button("Nie teraz") { close() }.keyboardShortcut(.cancelAction)
                Button("Przenieś do Kosza (\(Fmt.bytes(selectedSize)))") { trash() }
                    .buttonStyle(.glassProminent).keyboardShortcut(.defaultAction)
                    .disabled(selectedSize == 0 && !items.contains(where: \.selected))
            }
        }
        .padding(22)
        .frame(width: 560, height: 460)
        .background(AppBackdrop())
    }

    func trash() {
        var failed: [URL] = []
        for it in items where it.selected {
            if (try? FS.trash(it.url)) == nil { failed.append(it.url) }
        }
        if !failed.isEmpty { _ = Shell.adminRemove(failed) }
        close()
    }
}
