import SwiftUI
import AppKit

struct MaintenanceTask: Identifiable {
    let id: String
    let title: String
    let detail: String
    let icon: String
    let admin: Bool
    let command: String
    var selected = false
    /// zadanie wykonywane w programie (zamiast polecenia powłoki) – zwraca opis wyniku
    var native: (@Sendable () -> String)? = nil
}

enum Maintenance {
    static let lsregister = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

    static let all: [MaintenanceTask] = [
        MaintenanceTask(id: "purgeable", title: String(localized: "Odzyskaj miejsce „purgeable”"),
                        detail: String(localized: "Zmusza macOS do natychmiastowego zwolnienia miejsca, które trzyma „na zapas” (kopie iCloud, pamięć podręczna systemu, migawki). Trwa kilka sekund, zawsze zostaje min. 3 GB wolnego."),
                        icon: "externaldrive.badge.checkmark", admin: false, command: "",
                        native: { Purgeable.reclaim().log }),
        MaintenanceTask(id: "mail", title: String(localized: "Przebuduj indeks Poczty"),
                        detail: String(localized: "Gdy Poczta zwalnia, źle wyszukuje lub pokazuje puste wiadomości. Poczta zostanie zamknięta, a po ponownym otwarciu odbuduje indeks (wiadomości zostają)."),
                        icon: "envelope.badge", admin: false, command: "",
                        native: { Maintenance.reindexMail() }),
        MaintenanceTask(id: "ram", title: String(localized: "Zwolnij pamięć RAM"),
                        detail: String(localized: "Opróżnia nieaktywną pamięć podręczną dysku. Przydatne, gdy Mac zwalnia po długiej pracy."),
                        icon: "memorychip", admin: true, command: "/usr/sbin/purge"),
        MaintenanceTask(id: "dns", title: String(localized: "Wyczyść pamięć DNS"),
                        detail: String(localized: "Pomaga, gdy strony się nie otwierają albo pokazują starą wersję po zmianie serwera."),
                        icon: "network", admin: true, command: "/usr/bin/dscacheutil -flushcache; /usr/bin/killall -HUP mDNSResponder"),
        MaintenanceTask(id: "ls", title: String(localized: "Przebuduj bazę Launch Services"),
                        detail: String(localized: "Usuwa duplikaty w menu „Otwórz za pomocą” i naprawia złe skojarzenia plików z aplikacjami."),
                        icon: "arrow.triangle.2.circlepath", admin: false,
                        command: "\(lsregister) -kill -r -domain local -domain system -domain user"),
        MaintenanceTask(id: "ql", title: String(localized: "Wyczyść cache Quick Look"),
                        detail: String(localized: "Naprawia złe lub stare miniatury i podglądy plików w Finderze."),
                        icon: "eye", admin: false, command: "/usr/bin/qlmanage -r cache; /usr/bin/qlmanage -r"),
        MaintenanceTask(id: "icons", title: String(localized: "Odśwież cache ikon"),
                        detail: String(localized: "Naprawia złe lub puste ikony w Finderze i Docku. Dock uruchomi się ponownie."),
                        icon: "app.dashed", admin: true,
                        command: "/bin/rm -rf /Library/Caches/com.apple.iconservices.store; /usr/bin/find /private/var/folders -name com.apple.iconservices -prune -exec /bin/rm -rf {} + 2>/dev/null; /usr/bin/killall Dock; true"),
        MaintenanceTask(id: "fonts", title: String(localized: "Wyczyść cache czcionek"),
                        detail: String(localized: "Naprawia znikające lub źle wyświetlane czcionki. Zalecany restart po wykonaniu."),
                        icon: "textformat", admin: true, command: "/usr/bin/atsutil databases -remove; /usr/bin/atsutil server -shutdown; /usr/bin/atsutil server -ping; true"),
        MaintenanceTask(id: "spotlight", title: String(localized: "Przebuduj indeks Spotlight"),
                        detail: String(localized: "Gdy wyszukiwanie nie znajduje plików. Indeksowanie trwa potem od kilkunastu minut do kilku godzin."),
                        icon: "magnifyingglass", admin: true, command: "/usr/bin/mdutil -E /"),
        MaintenanceTask(id: "snap", title: String(localized: "Usuń lokalne migawki Time Machine"),
                        detail: String(localized: "Odzyskuje miejsce zajęte przez migawki (kopie w Time Machine na dysku zewnętrznym zostają)."),
                        icon: "clock.arrow.circlepath", admin: true, command: "/usr/bin/tmutil deletelocalsnapshots /"),
        MaintenanceTask(id: "verify", title: String(localized: "Sprawdź dysk startowy"),
                        detail: String(localized: "Weryfikuje strukturę systemu plików (tylko odczyt). Wynik pokaże się poniżej."),
                        icon: "stethoscope", admin: true, command: "/usr/sbin/diskutil verifyVolume /"),
    ]

    /// Usuwa plik indeksu Poczty (Envelope Index) – Mail odbuduje go przy starcie. Wiadomości nie są ruszane.
    static func reindexMail() -> String {
        guard FS.hasFullDiskAccess else { return String(localized: "wymaga Pełnego dostępu do dysku (Ustawienia).") }
        let indexes = FS.children(FS.lib("Mail")).filter { $0.lastPathComponent.hasPrefix("V") }.flatMap { v in
            FS.children(v.appendingPathComponent("MailData")).filter { $0.lastPathComponent.hasPrefix("Envelope Index") }
        }
        guard !indexes.isEmpty else { return String(localized: "nie znaleziono indeksu Poczty.") }
        let wasRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.mail").isEmpty
        if wasRunning {
            _ = Shell.appleScript("tell application id \"com.apple.mail\" to quit")
            for _ in 0..<20 where !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.mail").isEmpty { usleep(500_000) }
            if !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.mail").isEmpty { return String(localized: "Poczta nie zamknęła się – zamknij ją i spróbuj ponownie.") }
        }
        var removed = 0
        for f in indexes where (try? FileManager.default.removeItem(at: f)) != nil { removed += 1 }
        _ = Shell.run("/usr/bin/open", ["-b", "com.apple.mail"])
        return removed == indexes.count ? String(localized: "gotowe – Poczta odbudowuje indeks (może to potrwać kilka minut).") : String(localized: "usunięto \(removed) z \(indexes.count) plików indeksu.")
    }

    /// Uruchamia zadania: wszystkie wymagające uprawnień – jednym zapytaniem o hasło.
    static func run(_ tasks: [MaintenanceTask]) -> String {
        var log = ""
        let user = tasks.filter { !$0.admin }
        let admin = tasks.filter(\.admin)
        for t in user {
            if let n = t.native { log += String(localized: "• \(t.title): \(n())\n"); continue }
            let r = Shell.run("/bin/sh", ["-c", t.command])
            log += (r.status == 0 ? String(localized: "• \(t.title): gotowe") : String(localized: "• \(t.title): błąd (\(r.status))")) + "\n"
        }
        if !admin.isEmpty {
            // każde zadanie oddzielone znacznikiem, żeby rozpoznać wynik
            let script = admin.map { "echo '### \($0.id)'; ( \($0.command) ) 2>&1 | /usr/bin/tail -n 4; echo \"### status $?\"" }
                .joined(separator: "; ")
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            p.arguments = ["-e", "do shell script \(Shell.asString(script)) with administrator privileges"]
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = pipe
            try? p.run()
            let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            p.waitUntilExit()
            if p.terminationStatus != 0 {
                log += String(localized: "• Zadania administracyjne: anulowano lub błąd.\n")
            } else {
                for t in admin {
                    var detail = ""
                    if let r = out.range(of: "### \(t.id)") {
                        let rest = out[r.upperBound...]
                        let end = rest.range(of: "### status")?.lowerBound ?? rest.endIndex
                        detail = rest[..<end].trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                    log += String(localized: "• \(t.title): gotowe") + (t.id == "verify" && !detail.isEmpty ? "\n\(detail)" : "") + "\n"
                }
            }
        }
        return log
    }
}

@MainActor
final class MaintenanceVM: ObservableObject {
    @Published var tasks = Maintenance.all
    @Published var running = false
    @Published var log = ""

    func run() {
        let chosen = tasks.filter(\.selected)
        guard !chosen.isEmpty else { return }
        running = true
        log = ""
        Task.detached(priority: .userInitiated) {
            let out = Maintenance.run(chosen)
            await MainActor.run {
                self.log = out
                self.running = false
                for i in self.tasks.indices { self.tasks[i].selected = false }
            }
        }
    }
}

struct MaintenanceView: View {
    @ObservedObject var vm: MaintenanceVM

    var body: some View {
        VStack(spacing: 0) {
            PaneHeader(title: String(localized: "Konserwacja"), subtitle: String(localized: "Narzędzia naprawcze macOS – wybierz, co uruchomić. Zadania systemowe poproszą o hasło tylko raz.")) {
                Button(vm.running ? String(localized: "Wykonywanie…") : String(localized: "Uruchom zaznaczone")) { vm.run() }
                    .buttonStyle(.glassProminent).controlSize(.large)
                    .disabled(vm.running || !vm.tasks.contains(where: \.selected))
            }
            List {
                ForEach($vm.tasks) { $t in
                    HStack(spacing: 12) {
                        Toggle("", isOn: $t.selected).labelsHidden().toggleStyle(.checkbox)
                        IconTile(symbol: t.icon, tint: .teal)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(t.title).font(.headline)
                                if t.admin { Image(systemName: "lock.fill").font(.caption).foregroundStyle(.secondary).help("Wymaga hasła administratora") }
                            }
                            Text(t.detail).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                    .onTapGesture { t.selected.toggle() }
                }
            }
            if vm.running || !vm.log.isEmpty {
                Divider()
                ScrollView {
                    HStack {
                        if vm.running { ProgressView().controlSize(.small) }
                        Text(vm.log.isEmpty ? String(localized: "Wykonywanie zadań…") : vm.log).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                        Spacer()
                    }
                    .padding(14)
                }
                .frame(maxHeight: 180)
            }
        }
    }
}
