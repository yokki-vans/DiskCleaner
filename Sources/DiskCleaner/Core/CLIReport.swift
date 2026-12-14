import Foundation

/// Режимы для проверки из терминала: `DiskCleaner --report [id]` и `--selftest-clean <путь>`.
enum CLIReport {
    static func run(categories filter: String?) {
        if let v = VolumeInfo.startup {
            print(tr("Disk %1$@ [%2$@]. Total %3$@, available %4$@", v.name, v.fsType, Fmt.bytes(v.total), Fmt.bytes(v.available)))
        }
        let p = ScanProgress()
        for c in Categories.all where filter == nil || c.id == filter {
            let t0 = Date()
            let r = c.scan(p)
            let total = r.items.reduce(Int64(0)) { $0 + $1.size }
            let sel = r.items.filter { $0.preselected && $0.blockedReason == nil }.reduce(Int64(0)) { $0 + $1.size }
            print(String(format: tr("\n== %@: %@ (%@ selected by default), %d items, %.1f s"),
                         c.title, Fmt.bytes(total), Fmt.bytes(sel), r.items.count, Date().timeIntervalSince(t0)))
            if let n = r.note { print("   ℹ︎ \(n)") }
            for i in r.items.prefix(8) {
                let block = Cleaner.precheck(i).map { " ⛔︎ \($0)" } ?? ""
                print("   \(i.preselected ? "[x]" : "[ ]") \(Fmt.bytes(i.size).padding(toLength: 10, withPad: " ", startingAt: 0)) \(i.title)\(block)")
            }
            if r.items.count > 8 { print(tr("   … and %@ more", r.items.count - 8)) }
        }
    }

    /// Самопроверка удаления: находит указанный путь среди элементов категории «Кэши» и отправляет в Корзину.
    static func selftestClean(path: String) {
        let target = URL(fileURLWithPath: path).standardizedFileURL.path
        let r = Categories.userCaches.scan(ScanProgress())
        guard let item = r.items.first(where: { $0.urls.contains { $0.standardizedFileURL.path == target } }) else {
            print(tr("Item not found in the App Caches category: %@", target)); return
        }
        print(tr("Found %1$@, %2$@. Check result: %3$@", item.title, Fmt.bytes(item.size), Cleaner.precheck(item) ?? "ok"))
        let res = Cleaner.execute([item], mode: .trash, recheck: { _ in nil }, onProgress: { _, _ in })
        for x in res { print("\(x.ok ? "OK" : "FAIL"): \(x.item.title) — \(x.message)") }
        // Проверка защит
        for p in ["/System/Library", homePath + "/Library/Keychains/login.keychain-db", homePath + "/Documents/x",
                  homePath, homePath + "/.ssh/id_rsa", homePath + "/Library/Caches"] {
            print("guard \(p): \(SafetyGuard.check(URL(fileURLWithPath: p)).reason ?? "ok")")
        }
    }

    /// Самопроверка переноса: копия + проверка на указанный том, затем копия удаляется. Оригинал не трогается.
    static func selftestMigrate(src: String, volume: String) {
        let source = URL(fileURLWithPath: src)
        guard let vol = VolumeInfo.load(URL(fileURLWithPath: volume)) else { print(tr("Volume not found")); return }
        let info = Migrator.analyze(source)
        let method = Migrator.chooseMethod(source: info, target: vol)
        print(tr("Source: %1$@, files: %2$@, links: %3$@, bundles: %4$@", Fmt.bytes(info.size), info.files, info.symlinks, info.bundles))
        print(tr("Volume: %1$@ [%2$@], method: %3$@", vol.name, vol.fsType, method))
        let dir = vol.url.appendingPathComponent("DiskCleaner-selftest")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dst: URL
        if case .tar = method { dst = dir.appendingPathComponent(source.lastPathComponent + ".tar") }
        else { dst = dir.appendingPathComponent(source.lastPathComponent) }
        let c = Migrator.copy(source, to: dst, method: method, target: vol)
        print(tr("Copy: %1$@ %2$@", c.ok, c.message))
        let p = ScanProgress()
        let v: (ok: Bool, message: String)
        if case .tar = method { v = Migrator.verifyTar(src: source, tar: dst, checksums: true, progress: p) }
        else { v = Migrator.verifyCopy(src: source, dst: dst, checksums: true, progress: p) }
        print(tr("Verification: %1$@ %2$@", v.ok, v.message))
        // Порча копии должна обнаруживаться
        if case .copy = method, let f = Migrator.enumerate(dst).first(where: { $0.kind == .file && $0.size > 0 && !($0.rel as NSString).lastPathComponent.hasPrefix("._") }) {
            let path = dst.deletingLastPathComponent().appendingPathComponent(f.rel)
            if var d = try? Data(contentsOf: path) { d[0] ^= 0xFF; try? d.write(to: path) }
            let v2 = Migrator.verifyCopy(src: source, dst: dst, checksums: true, progress: ScanProgress())
            print(tr("Corrupted copy check (expected to fail): %1$@ %2$@", v2.ok, v2.message))
        }
        try? FileManager.default.removeItem(at: dir)
        print(tr("Test copy removed: %@", !dir.exists))
    }
}
