import SwiftUI
import AppKit
import UserNotifications

// MARK: - Nawigacja z zewnątrz (powiadomienia, pasek menu)

@MainActor
final class AppNav: ObservableObject {
    static let shared = AppNav()
    @Published var pane: Pane?

    /// Pokazuje główne okno (otwiera je ponownie, jeśli było zamknięte) i przechodzi do zakładki.
    func show(_ p: Pane?) {
        if let p { pane = p }
        NSApp.activate(ignoringOtherApps: true)
        if let w = NSApp.windows.first(where: { $0.identifier?.rawValue.contains("main") == true && $0.canBecomeMain }) {
            w.makeKeyAndOrderFront(nil)
        } else {
            // zdarzenie „reopen” – SwiftUI ponownie otwiera okno Window(id: "main")
            NSWorkspace.shared.open(Bundle.main.bundleURL)
        }
    }
}

// MARK: - Powiadomienia systemowe

final class Notifier: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    static let shared = Notifier()

    func install() { UNUserNotificationCenter.current().delegate = self }

    func post(_ title: String, _ body: String, pane: Pane?, id: String) {
        let c = UNUserNotificationCenter.current()
        c.requestAuthorization(options: [.alert, .sound]) { ok, _ in
            guard ok else { Shell.notify(title, body); return }
            let n = UNMutableNotificationContent()
            n.title = title; n.body = body
            if let pane { n.userInfo = ["pane": pane.rawValue] }
            c.add(UNNotificationRequest(identifier: id, content: n, trigger: nil))
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let raw = response.notification.request.content.userInfo["pane"] as? String
        DispatchQueue.main.async {
            MainActor.assumeIsolated { AppNav.shared.show(raw.flatMap(Pane.init(rawValue:))) }
        }
        completionHandler()
    }
}

// MARK: - Nowe wersje Czystego Dysku (GitHub Releases)

struct AppRelease: Equatable {
    let version: String
    let url: URL
    let notes: String
}

enum SelfUpdate {
    static let enabledKey = "selfUpdateCheck"
    static let lastKey = "selfUpdateLast"
    static let api = URL(string: "https://api.github.com/repos/vizimpl/clean-mac/releases/latest")!

    static var current: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0" }

    /// Porównanie numerów wersji: „1.10” > „1.9”.
    static func isNewer(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }

    /// Najnowsze wydanie – tylko adres strony wydania na github.com (pobiera użytkownik w przeglądarce).
    static func fetchLatest() async -> AppRelease? {
        var r = URLRequest(url: api, timeoutInterval: 15)
        r.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        r.setValue("CzystyDysk/\(current)", forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await URLSession.shared.data(for: r),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = j["tag_name"] as? String,
              let page = (j["html_url"] as? String).flatMap(URL.init(string:)),
              page.scheme == "https", page.host == "github.com" else { return nil }
        let v = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        return AppRelease(version: v, url: page, notes: j["body"] as? String ?? "")
    }
}

// MARK: - Asystent: powiadomienia o rzeczach wartych uwagi

@MainActor
final class Assistant {
    static let shared = Assistant()
    static let enabledKey = "assistant"
    private let d = UserDefaults.standard
    private var heavy: [pid_t: Int] = [:]     // ile kolejnych minut aplikacja zużywa dużo pamięci
    private var busy = false

    var enabled: Bool { d.object(forKey: Self.enabledKey) as? Bool ?? true }

    private func due(_ key: String, every: TimeInterval) -> Bool {
        let last = d.object(forKey: "asst." + key) as? Date ?? .distantPast
        return Date().timeIntervalSince(last) >= every
    }
    private func mark(_ key: String) { d.set(Date(), forKey: "asst." + key) }

    /// Wywoływane co minutę przez monitor.
    func tick(memTotal: UInt64) {
        guard enabled else { return }
        checkMemory(memTotal: memTotal)
        guard !busy else { return }
        busy = true
        let trashDue = due("trash.check", every: 6 * 3600) && due("trash", every: 3 * 86_400)
        let appsDue = due("apps", every: 7 * 86_400)
        let adwareDue = due("adware", every: 7 * 86_400)
        if trashDue { mark("trash.check") }
        if appsDue { mark("apps") }
        if adwareDue { mark("adware") }
        let known = Set(d.stringArray(forKey: "asst.adware.known") ?? [])
        Task.detached(priority: .background) {
            var notes: [(String, String, Pane?, String)] = []
            if trashDue {
                let s = FS.size(of: FS.h(".Trash"))
                if s > 5_000_000_000 {
                    notes.append((String(localized: "Kosz zajmuje \(Fmt.bytes(s))"),
                                  String(localized: "Opróżnij Kosz, by odzyskać to miejsce."), .cleanup, "trash"))
                }
            }
            if appsDue {
                let (n, total) = Assistant.unusedLargeApps()
                if n > 0 && total > 2_000_000_000 {
                    notes.append((String(localized: "Nieużywane aplikacje: \(n) (\(Fmt.bytes(total)))"),
                                  String(localized: "Nie otwierano ich od pół roku. Sprawdź je w Deinstalatorze."), .uninstall, "apps"))
                }
            }
            var newKnown = known
            if adwareDue {
                let high = Protection.scan { _ in }.findings.filter { $0.severity == .high }
                let fresh = high.filter { !known.contains($0.title) }
                newKnown.formUnion(high.map(\.title))
                if !fresh.isEmpty {
                    notes.append((String(localized: "Ochrona: podejrzane elementy (\(fresh.count))"),
                                  fresh.prefix(3).map(\.title).joined(separator: ", "), .protection, "adware"))
                }
            }
            let result = notes, kn = Array(newKnown)
            await MainActor.run {
                for (t, b, p, id) in result {
                    Notifier.shared.post(t, b, pane: p, id: id)
                    if id == "trash" { self.mark("trash") }
                }
                self.d.set(kn, forKey: "asst.adware.known")
                self.busy = false
            }
        }
    }

    /// Aplikacja zużywająca ≥ 20% pamięci (min. 4 GB) przez 5 minut – raz dziennie na aplikację.
    private func checkMemory(memTotal: UInt64) {
        guard let top = Health.topApps(limit: 1).first else { return }
        let limit = max(4_000_000_000, memTotal / 5)
        heavy = heavy.filter { $0.key == top.pid }
        guard top.memory >= limit else { heavy[top.pid] = 0; return }
        heavy[top.pid, default: 0] += 1
        let key = "ram." + (top.app.bundleIdentifier ?? top.name)
        if heavy[top.pid] == 5, due(key, every: 86_400) {
            mark(key)
            Notifier.shared.post(String(localized: "\(top.name) zużywa \(Fmt.bytes(Int64(top.memory))) pamięci"),
                                 String(localized: "Jeśli Mac zwalnia, zamknij lub uruchom ponownie tę aplikację."), pane: .overview, id: "ram")
        }
    }

    /// Aplikacje (bez Apple) nieotwierane od 180 dni i większe niż 500 MB.
    nonisolated static func unusedLargeApps() -> (Int, Int64) {
        var n = 0, total: Int64 = 0
        let cutoff = Date().addingTimeInterval(-180 * 86_400)
        for a in FS.children(URL(fileURLWithPath: "/Applications")) where a.pathExtension == "app" {
            guard let info = UninstallerVM.info(a), !info.isApple, let used = info.lastUsed, used < cutoff else { continue }
            let s = FS.size(of: a)
            if s > 500_000_000 { n += 1; total += s }
        }
        return (n, total)
    }
}
