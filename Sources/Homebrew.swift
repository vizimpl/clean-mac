import Foundation

/// Integracja z Homebrew: nieaktualne pakiety, `brew cleanup`, aplikacje instalowane jako cask.
struct BrewPackage: Identifiable {
    var id: String { (cask ? "cask:" : "") + name }
    let name: String
    let installed: String
    let latest: String
    let cask: Bool
}

enum Homebrew {
    static var brew: String? {
        ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"].first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// brew bez automatycznej aktualizacji indeksu i podpowiedzi.
    static func run(_ args: [String], timeout: TimeInterval?) -> (status: Int32, out: String) {
        guard let b = brew else { return (-1, "") }
        return Shell.run("/usr/bin/env", ["HOMEBREW_NO_AUTO_UPDATE=1", "HOMEBREW_NO_ENV_HINTS=1", "HOMEBREW_NO_INSTALL_CLEANUP=1", b] + args,
                         timeout: timeout)
    }

    static func outdated() -> [BrewPackage] {
        let r = run(["outdated", "--json=v2"], timeout: 120)
        guard r.status == 0, let start = r.out.firstIndex(of: "{"),
              let j = try? JSONSerialization.jsonObject(with: Data(r.out[start...].utf8)) as? [String: Any] else { return [] }
        func parse(_ key: String, cask: Bool) -> [BrewPackage] {
            (j[key] as? [[String: Any]] ?? []).compactMap { p in
                guard let name = p["name"] as? String else { return nil }
                let inst = (p["installed_versions"] as? [String])?.last ?? ""
                return BrewPackage(name: name, installed: inst, latest: p["current_version"] as? String ?? "", cask: cask)
            }
        }
        return (parse("formulae", cask: false) + parse("casks", cask: true)).sorted { $0.name < $1.name }
    }

    /// Ile zwolni `brew cleanup` (z „This operation would free approximately 614.5MB”).
    static func cleanupEstimate() -> Int64 {
        let out = run(["cleanup", "-n"], timeout: 120).out
        return parseFree(out)
    }

    static func parseFree(_ out: String) -> Int64 {
        guard let r = out.range(of: #"approximately ([0-9.,]+)\s*([KMGT]?B)"#, options: .regularExpression) else { return 0 }
        let m = String(out[r]).replacingOccurrences(of: "approximately", with: "").trimmingCharacters(in: .whitespaces)
        let num = Double(m.prefix { "0123456789.,".contains($0) }.replacingOccurrences(of: ",", with: "")) ?? 0
        let unit = m.drop { "0123456789., ".contains($0) }
        let mult: Double = ["KB": 1e3, "MB": 1e6, "GB": 1e9, "TB": 1e12][String(unit)] ?? 1
        return Int64(num * mult)
    }

    /// Nazwa pliku aplikacji (np. „Visual Studio Code.app”) → token casku.
    static func caskApps() -> [String: String] {
        let r = run(["info", "--cask", "--installed", "--json=v2"], timeout: 120)
        guard r.status == 0, let start = r.out.firstIndex(of: "{"),
              let j = try? JSONSerialization.jsonObject(with: Data(r.out[start...].utf8)) as? [String: Any] else { return [:] }
        var map: [String: String] = [:]
        for c in j["casks"] as? [[String: Any]] ?? [] {
            guard let token = c["token"] as? String else { continue }
            for a in c["artifacts"] as? [[String: Any]] ?? [] {
                for app in a["app"] as? [Any] ?? [] {
                    if let s = app as? String { map[(s as NSString).lastPathComponent] = token }
                    else if let d = app as? [String: Any], let t = d["target"] as? String { map[(t as NSString).lastPathComponent] = token }
                }
            }
        }
        return map
    }

    /// Po przeniesieniu aplikacji do Kosza – usuwa wpis casku, by brew nie próbował jej aktualizować.
    static func forgetCask(_ token: String) -> Bool {
        run(["uninstall", "--cask", "--force", token], timeout: 300).status == 0
    }
}
