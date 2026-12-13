import Foundation

/// `--engine-test`: test silnika usuwania na plikach w katalogu tymczasowym.
/// Przechodzi tę samą ścieżkę co przycisk „Wyczyść zaznaczone” (CleanupVM.scan → clean).
/// Nie dotyka żadnych prawdziwych danych i niczego nie przenosi do Kosza.
enum EngineTest {
    @MainActor
    static func run() -> Bool {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("czystydysk-test-\(getpid())")
        try? fm.removeItem(at: root)
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        func file(_ rel: String, _ bytes: Int = 4096) -> URL {
            let u = root.appendingPathComponent(rel)
            try? fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Data(repeating: 7, count: bytes).write(to: u)
            return u
        }

        // przygotowanie
        let perm = file("cache/stary.bin")
        let contentsDir = root.appendingPathComponent("logi")
        _ = file("logi/a.log"); _ = file("logi/b/c.log")
        let precious = file("cenne/dokument.txt")
        try? fm.createSymbolicLink(at: contentsDir.appendingPathComponent("link-do-cennego"), withDestinationURL: precious)
        let app = root.appendingPathComponent("Test.app")
        let langDE = file("Test.app/Contents/Resources/de.lproj/x.strings")
        let langPL = file("Test.app/Contents/Resources/pl.lproj/x.strings")
        let risky = file("ryzykowny.bin")

        let def = CategoryDef(id: "test", title: "Test", detail: "", icon: "testtube.2", tint: .gray,
                              defaultOn: true, needsFDA: false) {
            [CleanItem(url: perm, name: "trwale", size: 4096, selected: true, mode: .permanent),
             CleanItem(url: contentsDir, name: "zawartość", size: 8192, selected: true, mode: .contents),
             CleanItem(url: app, name: "języki", size: 4096, selected: true, mode: .parts, extra: [langDE.deletingLastPathComponent()]),
             CleanItem(url: risky, name: "ryzykowny", size: 4096, selected: true, mode: .permanent, risk: "test")]
        }
        let vm = CleanupVM(categories: [def])
        var ok = true
        func check(_ name: String, _ cond: Bool) { print("\(cond ? "✓" : "✗") \(name)"); ok = ok && cond }
        func wait(_ until: () -> Bool) {
            let end = Date().addingTimeInterval(20)
            while !until() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        }

        vm.scan(.report)
        wait { vm.hasScanned && !vm.scanning }
        let riskyItem = vm.results.first?.items.first { $0.risk != nil }
        check("pozycja do weryfikacji domyślnie odznaczona", riskyItem?.selected == false)
        vm.setAll(true)
        check("„Zaznacz wszystko” nie zaznacza pozycji do weryfikacji", vm.selectedRisky.isEmpty)

        vm.clean()
        wait { !vm.cleaning && !vm.scanning }
        check("tryb trwały usuwa plik", !fm.fileExists(atPath: perm.path))
        check("tryb „zawartość” zostawia folder", fm.fileExists(atPath: contentsDir.path))
        check("tryb „zawartość” usuwa pliki i podfoldery", (try? fm.contentsOfDirectory(atPath: contentsDir.path))?.isEmpty == true)
        check("dowiązanie usunięte, ale plik docelowy nietknięty", fm.fileExists(atPath: precious.path))
        check("języki: usunięty nieużywany (de)", !fm.fileExists(atPath: langDE.path))
        check("języki: zostaje polski i sama aplikacja", fm.fileExists(atPath: langPL.path) && fm.fileExists(atPath: app.path))
        check("odznaczona pozycja do weryfikacji zostaje", fm.fileExists(atPath: risky.path))
        check("brak zgłoszonych błędów", vm.failures.isEmpty)

        // ukryte pliki (tylko skan – bez przenoszenia do Kosza)
        let hroot = root.appendingPathComponent("ukryte")
        _ = file("ukryte/.DS_Store", 100); _ = file("ukryte/widoczny.txt", 100)
        _ = file("ukryte/.ssh/id_test", 3000); _ = file("ukryte/pod/._kopia", 50); _ = file("ukryte/pod/zwykly.txt", 50)
        var flagged = file("ukryte/flaga.txt", 10)
        var rv = URLResourceValues(); rv.isHidden = true; try? flagged.setResourceValues(rv)
        let hv = HiddenFilesVM(); hv.root = hroot
        hv.scan(); wait { !hv.scanning }
        let n1 = Set(hv.items.map(\.name))
        check("ukryte: znalezione w folderze (.DS_Store, .ssh, flaga ukrycia)", n1 == [".DS_Store", ".ssh", "flaga.txt"])
        check("ukryte: rozmiar folderu policzony", (hv.items.first { $0.name == ".ssh" }?.size ?? 0) >= 3000)
        check("ukryte: .ssh oznaczone jako ważne, .DS_Store jako zbędne",
              hv.items.first { $0.name == ".ssh" }?.isImportant == true && hv.items.first { $0.name == ".DS_Store" }?.isJunk == true)
        hv.recursive = true; hv.scan(); wait { !hv.scanning }
        let n2 = Set(hv.items.map(\.name))
        check("ukryte: w podfolderach, bez schodzenia do ukrytych folderów", n2 == [".DS_Store", ".ssh", "flaga.txt", "._kopia"])
        check("ukryte: Kosz i foldery systemowe zablokowane", HiddenItem(url: FS.home.appendingPathComponent(".Trash"), isDir: true, size: 0, modified: nil).isSystem)
        hv.selectJunk()
        check("ukryte: „Zaznacz zbędne” nie zaznacza ważnych", Set(hv.selectedItems.map(\.name)) == [".DS_Store", "._kopia"])

        // skaner adware – wzorce
        check("ochrona: znane nazwy adware rozpoznane", Protection.matchesKnownBad("com.MacKeeper.Helper") != nil
              && Protection.matchesKnownBad("Advanced Mac Cleaner") != nil && Protection.matchesKnownBad("com.google.keystone.agent") == nil)
        check("ochrona: program z ukrytego/tymczasowego folderu wykryty",
              Protection.inHiddenOrTempDir(FS.lib("Application Support/.xyz/run").path) && Protection.inHiddenOrTempDir("/Users/Shared/a/b")
              && !Protection.inHiddenOrTempDir("/Applications/Zoom.app/Contents/MacOS/zoom"))
        check("ochrona: rozpoznawanie programów Mach-O", Protection.isMachO(URL(fileURLWithPath: "/bin/ls")) && !Protection.isMachO(precious))

        // resztki po aplikacji wyrzuconej do Kosza (fałszywa aplikacja + unikalny folder w ~/Library/Caches, sprzątane od razu)
        let fakeId = "pl.vizim.czystydysk-test.smartdelete\(getpid())"
        let fakeApp = root.appendingPathComponent("TestSmartDelete.app")
        try? fm.createDirectory(at: fakeApp.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        (["CFBundleIdentifier": fakeId, "CFBundleName": "TestSmartDelete"] as NSDictionary)
            .write(to: fakeApp.appendingPathComponent("Contents/Info.plist"), atomically: true)
        let leftover = FS.lib("Caches/" + fakeId)
        try? fm.createDirectory(at: leftover, withIntermediateDirectories: true)
        try? Data(repeating: 1, count: 5000).write(to: leftover.appendingPathComponent("cache.bin"))
        defer { try? fm.removeItem(at: leftover) }
        let fakeInfo = UninstallerVM.info(fakeApp)
        let found = fakeInfo.map { Leftovers.find(for: $0) } ?? []
        check("Kosz: resztki usuniętej aplikacji znalezione", fakeInfo?.bundleId == fakeId && found.contains { $0.url.standardizedFileURL == leftover.standardizedFileURL })
        check("Kosz: usunięta aplikacja nie jest uznana za zainstalowaną", !TrashWatcher.stillInstalled(fakeId))
        check("Kosz: aktualizowana aplikacja (np. Finder) uznana za zainstalowaną", TrashWatcher.stillInstalled("com.apple.finder"))

        // wersja 1.9: aktualizacje, Homebrew, Pobrane
        check("wersje: 1.10 > 1.9 > 1.8.1 > 1.8, 1.8 = 1.8.0", SelfUpdate.isNewer("1.10", than: "1.9") && SelfUpdate.isNewer("1.9", than: "1.8.1")
              && SelfUpdate.isNewer("1.8.1", than: "1.8") && !SelfUpdate.isNewer("1.8", than: "1.8.0") && !SelfUpdate.isNewer("1.7", than: "1.8"))
        check("Homebrew: odczyt „would free approximately”", Homebrew.parseFree("==> This operation would free approximately 614.5MB of disk space.") == 614_500_000
              && Homebrew.parseFree("free approximately 1.2GB") == 1_200_000_000 && Homebrew.parseFree("nic") == 0)
        let dl = root.appendingPathComponent("pobrane")
        _ = file("pobrane/Instalator.dmg", 9000); _ = file("pobrane/zdjecie.HEIC", 3000); _ = file("pobrane/umowa.pdf", 2000)
        _ = file("pobrane/projekt/plik.txt", 1000); _ = file("pobrane/archiwum.zip", 500); _ = file("pobrane/.ukryty", 10)
        let dvm = DownloadsVM(); dvm.folder = dl
        dvm.scan(); wait { dvm.scanned && !dvm.scanning }
        let kinds = Dictionary(uniqueKeysWithValues: dvm.items.map { ($0.name, $0.kind) })
        check("Pobrane: typy (instalator, obraz, dokument, folder, archiwum), bez ukrytych",
              kinds == ["Instalator.dmg": .installers, "zdjecie.HEIC": .images, "umowa.pdf": .documents, "projekt": .folders, "archiwum.zip": .archives])
        dvm.kind = .installers
        check("Pobrane: filtr typu i sortowanie wg rozmiaru", dvm.shown.map(\.name) == ["Instalator.dmg"] && dvm.items.first?.name == "Instalator.dmg")

        // wersja 2.0: reguły folderów, chmura, mapa miejsca
        var rule = FolderRule(name: "test", folder: dl.path, kinds: [DLKind.installers.rawValue, DLKind.archives.rawValue], olderThan: 30)
        check("Reguły: świeże pliki nie pasują (wiek)", RuleEngine.matches(rule).isEmpty)
        let later = Date().addingTimeInterval(40 * 86_400)
        check("Reguły: po 40 dniach pasują tylko instalatory i archiwa", Set(RuleEngine.matches(rule, now: later).map(\.name)) == ["Instalator.dmg", "archiwum.zip"])
        _ = file("pobrane/film.mp4.crdownload", 100)
        rule.kinds = []
        let all = Set(RuleEngine.matches(rule, now: later).map(\.name))
        check("Reguły: „wszystko” bez ukrytych i niedokończonych pobrań", !all.contains(".ukryty") && !all.contains("film.mp4.crdownload") && all.contains("projekt"))
        check("Chmura: nazwy usług", Cloud.displayName("GoogleDrive-jan@x.pl") == "Google Drive (jan@x.pl)" && Cloud.displayName("OneDrive-Osobisty") == "OneDrive (Osobisty)"
              && Cloud.displayName("Dropbox") == "Dropbox")
        let (cp, cf) = Cloud.scan(CloudProvider(root: dl, name: "test"))
        check("Chmura: skan lokalnych plików (bez ukrytych)", cf.count == 6 && cp.localCount == 6 && cp.cloudOnly == 0 && !cf.contains { $0.name == ".ukryty" })
        check("Chmura: plik spoza chmury nie jest zwalniany", { if case .notSynced = Cloud.evict(dl.appendingPathComponent("umowa.pdf")) { return true }; return false }())
        let (tot, parts) = FS.sizeBreakdown(of: dl)
        check("Mapa miejsca: podział folderu zgodny z rozmiarem całości", tot == FS.size(of: dl) && parts.reduce(0) { $0 + $1.size } == tot
              && parts.first?.name == "Instalator.dmg" && parts.contains { $0.name == "projekt" && $0.isDir })

        // ochrona
        check("ścieżki systemowe chronione (/System, /etc/hosts, /Volumes/X)",
              FS.isProtected(URL(fileURLWithPath: "/System/Library")) && FS.isProtected(URL(fileURLWithPath: "/etc/hosts"))
              && FS.isProtected(URL(fileURLWithPath: "/Volumes/Dane")))
        check("katalog domowy i Biblioteka chronione", FS.isProtected(FS.home) && FS.isProtected(FS.lib("")))
        check("odmowa usunięcia chronionej ścieżki", FS.delete(URL(fileURLWithPath: "/System/Library/nie-istnieje"), mode: .permanent).ok == false)
        return ok
    }
}
