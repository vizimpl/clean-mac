import Foundation

/// Miejsce „purgeable” – pliki, które macOS sam usuwa dopiero, gdy brakuje miejsca
/// (kopie iCloud, pobrane aktualizacje, pamięć podręczna systemu, migawki).
/// Metoda jak w MacCleaner Pro: chwilowo rezerwujemy wolne bloki (F_PREALLOCATE – bez zapisu danych,
/// bez zużycia SSD), aż system sam zwolni miejsce purgeable. Plik jest odłączony od razu po utworzeniu,
/// więc nawet po awarii programu miejsce wraca do systemu.
enum Purgeable {
    struct Result { let freed: Int64; let before: Int64; let after: Int64; let log: String }

    /// zawsze zostawiamy co najmniej tyle wolnego miejsca
    static let floor: Int64 = 3_000_000_000

    static func capacity() -> (free: Int64, important: Int64) {
        let keys: Set<URLResourceKey> = [.volumeAvailableCapacityKey, .volumeAvailableCapacityForImportantUsageKey]
        guard let v = try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: keys),
              let free = v.volumeAvailableCapacity else { return (0, 0) }
        let f = Int64(free)
        let purge = max(Disk.recoveryEstimate() ?? 0, Int64(v.volumeAvailableCapacityForImportantUsage ?? 0) - f)
        return (f, f + max(0, purge))
    }

    private static let running = NSLock()

    static func reclaim(progress: ((Double) -> Void)? = nil) -> Result {
        guard running.try() else { return Result(freed: 0, before: 0, after: 0, log: String(localized: "Odzyskiwanie już trwa.")) }
        defer { running.unlock() }
        // 1) migawki Time Machine – zwalnia je sam system (bez hasła)
        _ = Shell.run("/usr/bin/tmutil", ["thinlocalsnapshots", "/", "999999999999", "4"], timeout: 120)

        let (f0, i0) = capacity()
        let before = i0 - f0
        guard before > 200_000_000 else {
            return Result(freed: 0, before: before, after: before, log: String(localized: "Brak miejsca purgeable do odzyskania."))
        }
        let path = FS.lib("Caches/pl.vizim.czystydysk.purge.tmp").path
        let fd = open(path, O_RDWR | O_CREAT | O_TRUNC, 0o600)
        guard fd >= 0 else { return Result(freed: 0, before: before, after: before, log: String(localized: "Nie udało się utworzyć pliku tymczasowego.")) }
        unlink(path)

        let chunk: Int64 = 1_000_000_000
        let target = f0 - floor
        var reserved: Int64 = 0
        let start = Date()
        while Date().timeIntervalSince(start) < 60 {
            let (free, imp) = capacity()
            if imp - free < 200_000_000 { break }                 // purgeable wyczerpane
            let step = min(chunk, free - floor)
            if step < 100_000_000 {
                // system właśnie zwalnia miejsce – daj mu chwilę
                usleep(500_000)
                if capacity().free - floor < 100_000_000 { break }
                continue
            }
            var st = fstore_t(fst_flags: UInt32(F_ALLOCATEALL), fst_posmode: Int32(F_PEOFPOSMODE),
                              fst_offset: 0, fst_length: off_t(step), fst_bytesalloc: 0)
            if fcntl(fd, F_PREALLOCATE, &st) == -1 { usleep(300_000); continue }
            reserved += step
            ftruncate(fd, off_t(reserved))
            if target > 0 { progress?(min(1, Double(reserved) / Double(target))) }
        }
        ftruncate(fd, 0)
        close(fd)
        usleep(1_500_000)
        let (f1, i1) = capacity()
        let freed = max(0, f1 - f0)
        let after = i1 - f1
        return Result(freed: freed, before: before, after: after,
                      log: String(localized: "Odzyskano \(Fmt.bytes(freed)). Miejsce purgeable: \(Fmt.bytes(before)) → \(Fmt.bytes(after))."))
    }
}
