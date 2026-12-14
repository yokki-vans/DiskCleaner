import SwiftUI
import AppKit

/// Отладка: при DISKCLEANER_SNAPSHOT=<папка> приложение само проходит по экранам и сохраняет снимки своего окна
/// (не требует разрешения на запись экрана). Ничего не удаляет.
@MainActor
enum DebugSnapshot {
    static var directory: String? { ProcessInfo.processInfo.environment["DISKCLEANER_SNAPSHOT"] }

    private typealias CaptureFn = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
    /// CGWindowListCreateImage помечен устаревшим, но для собственных окон процесса работает без разрешения
    /// на запись экрана и, в отличие от cacheDisplay, показывает настоящее стекло и размытие.
    private static let capture: CaptureFn? = {
        guard let h = dlopen(nil, RTLD_NOW), let sym = dlsym(h, "CGWindowListCreateImage") else { return nil }
        return unsafeBitCast(sym, to: CaptureFn.self)
    }()

    static func snap(_ name: String) {
        guard let dir = directory else { return }
        if let capture {
            var any = false
            for w in NSApp.windows where w.isVisible && w.windowNumber > 0 {
                // .null rect = границы окна; optionIncludingWindow = 8; boundsIgnoreFraming = 1; bestResolution = 8
                guard let img = capture(.null, 8, UInt32(w.windowNumber), 1 | 8)?.takeRetainedValue() else { continue }
                let rep = NSBitmapImageRep(cgImage: img)
                let suffix = w.isSheet ? "-sheet" : ""
                try? rep.representation(using: .png, properties: [:])?
                    .write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name)\(suffix).png"))
                any = true
            }
            if any { return }
        }
        for (i, w) in NSApp.windows.enumerated() where w.isVisible {
            guard let view = w.contentView?.superview ?? w.contentView,
                  let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
            view.cacheDisplay(in: view.bounds, to: rep)
            let suffix = w.isSheet ? "-sheet" : (i == 0 ? "" : "-\(i)")
            try? rep.representation(using: .png, properties: [:])?
                .write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name)\(suffix).png"))
        }
    }

    static func wait(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9)) }

    static func waitUntil(_ cond: () -> Bool, timeout: Double = 300) async {
        let start = Date()
        while !cond() && Date().timeIntervalSince(start) < timeout { await wait(0.5) }
    }

    static let runDeletion = Notification.Name("DiskCleanerDebugRunDeletion")

    // MARK: Тест окна удаления (DISKCLEANER_DELETETEST=1) — удаляет только свои тестовые папки, в Корзину

    static func deleteTest(app: AppState, simple: Bool) async {
        let root = home("Library/Caches/DiskCleanerAnimTest")
        try? FileManager.default.removeItem(at: root)
        var items: [CleanItem] = []
        for i in 1...40 {
            let d = root.appendingPathComponent(String(format: "item-%02d", i))
            try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
            let bytes = Data(count: 200_000 * (1 + i % 7))
            try? bytes.write(to: d.appendingPathComponent("blob.bin"))
            items.append(CleanItem(id: d.path, title: tr("Test cache %@", i), detail: d.tildePath,
                                   size: DirScanner.size(of: d), action: .files([d])))
        }
        app.deletion = DeletionRequest(title: simple ? tr("Freeing Up Space") : tr("Cleanup"), items: items, simple: simple)
        await wait(0.6)
        snap("d1-checking")
        await wait(2.5)
        snap("d2-preview")
        NotificationCenter.default.post(name: runDeletion, object: nil)
        await wait(2.2)
        snap("d3-running")
        await wait(4.0)
        snap("d4-done-burst")
        await wait(2.0)
        snap("d5-done")
        app.deletion = nil
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: Тест прокрутки (DISKCLEANER_SCROLLTEST=1)

    /// Самая высокая прокрутка в окне — список категорий.
    static func mainScrollView() -> NSScrollView? {
        func all(_ v: NSView) -> [NSScrollView] { (v as? NSScrollView).map { [$0] } ?? [] + v.subviews.flatMap(all) }
        guard let root = NSApp.windows.first(where: { $0.isVisible && !$0.isSheet })?.contentView else { return nil }
        return all(root).max { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }
    }

    /// Прокрутка колесом внутри своего окна (без разрешений: событие отправляется своему же окну).
    static func scrollWheel(_ dy: Int32) {
        guard let w = NSApp.windows.first(where: { $0.isVisible && !$0.isSheet }),
              let sv = mainScrollView(),
              let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: dy, wheel2: 0, wheel3: 0) else { return }
        let p = sv.convert(NSPoint(x: sv.bounds.midX, y: sv.bounds.midY), to: nil)
        let screen = w.convertPoint(toScreen: p)
        cg.location = CGPoint(x: screen.x, y: (NSScreen.screens.first?.frame.height ?? 0) - screen.y)
        if let e = NSEvent(cgEvent: cg) { w.sendEvent(e) }
    }

    static func scrollTest(app: AppState, cleanup: CleanupModel) async {
        var log = ""
        func note(_ s: String) { log += s + "\n"; print(s) }
        UserDefaults.standard.set("pro", forKey: "uiMode")
        app.section = .cleanup
        await wait(1)
        await waitUntil { !cleanup.isScanning }
        for c in cleanup.categories { c.enabled = true; c.expanded = true }
        await wait(2)
        var maxY: CGFloat = 0, jumps = 0, last: CGFloat = 0
        for step in 0..<120 {
            for _ in 0..<4 { scrollWheel(-60) }
            await wait(0.12)
            guard let sv = mainScrollView() else { note("нет прокрутки"); break }
            let y = sv.contentView.bounds.origin.y
            let h = sv.documentView?.frame.height ?? 0
            if y + 200 < last { jumps += 1; note("ПРЫЖОК на шаге \(step): \(Int(last)) → \(Int(y)) (высота \(Int(h)))") }
            last = y; maxY = max(maxY, y)
            if step % 20 == 0 { note("шаг \(step): y=\(Int(y)) из \(Int(h - sv.contentView.bounds.height))") }
        }
        if let sv = mainScrollView() {
            let bottom = (sv.documentView?.frame.height ?? 0) - sv.contentView.bounds.height
            note("ИТОГ: y=\(Int(sv.contentView.bounds.origin.y)), низ=\(Int(bottom)), макс=\(Int(maxY)), прыжков=\(jumps)")
        }
        snap("scroll-end")
        try? log.write(toFile: directory! + "/scroll.txt", atomically: true, encoding: .utf8)
    }

    static func run(app: AppState, overview: OverviewModel, cleanup: CleanupModel, uninstall: UninstallModel, migrate: MigrationModel) async {
        guard directory != nil else { return }
        if let m = ProcessInfo.processInfo.environment["DISKCLEANER_DELETETEST"] {
            if ProcessInfo.processInfo.environment["DISKCLEANER_DARK"] == "1" { NSApp.appearance = NSAppearance(named: .darkAqua) }
            await wait(1.5)
            await deleteTest(app: app, simple: m == "simple")
            try? "done".write(toFile: directory! + "/DONE", atomically: true, encoding: .utf8)
            return
        }
        if ProcessInfo.processInfo.environment["DISKCLEANER_SCROLLTEST"] == "1" {
            let saved = UserDefaults.standard.string(forKey: "uiMode")
            await scrollTest(app: app, cleanup: cleanup)
            if let saved { UserDefaults.standard.set(saved, forKey: "uiMode") }
            try? "done".write(toFile: directory! + "/DONE", atomically: true, encoding: .utf8)
            return
        }
        if ProcessInfo.processInfo.environment["DISKCLEANER_DARK"] == "1" { NSApp.appearance = NSAppearance(named: .darkAqua) }
        let savedMode = UserDefaults.standard.string(forKey: "uiMode")
        // Простой режим
        UserDefaults.standard.set("simple", forKey: "uiMode")
        app.section = .home
        await wait(2)
        snap("0a-simple-scanning")
        await waitUntil { !cleanup.isScanning }
        await wait(1)
        snap("0b-simple-home")
        app.deletion = DeletionRequest(title: tr("Freeing Up Space"), items: cleanup.simpleAll, simple: true)
        await wait(4)
        snap("0c-simple-preview")
        app.deletion = nil
        await wait(1)
        app.lastSimpleFreed = cleanup.simpleSize
        await wait(1.5)
        snap("0d-simple-done")
        app.lastSimpleFreed = nil
        // Pro
        UserDefaults.standard.set("pro", forKey: "uiMode")
        app.section = .overview
        await wait(1.5)
        snap("1-overview-empty")
        overview.scanHome()
        await wait(2)
        snap("2-overview-scanning")
        await waitUntil { !overview.scanning }
        await wait(1)
        snap("3-overview")
        if let lib = overview.root?.children.first(where: { $0.name == "Library" }) {
            overview.open(lib)
            await wait(1)
            snap("4-overview-library")
        }
        app.section = .cleanup
        await wait(1)
        await waitUntil { !cleanup.isScanning }
        for c in cleanup.categories where ["browsers"].contains(c.id) { c.expanded = true }
        await wait(1)
        snap("5-cleanup")
        app.deletion = DeletionRequest(title: tr("Cleanup Preview"), items: cleanup.selectedItems)
        await wait(4)
        snap("6-preview")
        app.deletion = nil
        await wait(1)
        app.section = .migrate
        await wait(1.5)
        if let m = migrate.volumes.first?.id { migrate.targetID = m }
        migrate.setSource(home("Downloads/mac-os"))
        await wait(3)
        snap("7-migrate")
        app.section = .uninstall
        await wait(1)
        await waitUntil { !uninstall.loading }
        if let a = uninstall.apps.first(where: { $0.name.contains("Chrome") }) ?? uninstall.apps.first { uninstall.select(a.id) }
        await wait(4)
        snap("8-uninstall")
        if let savedMode { UserDefaults.standard.set(savedMode, forKey: "uiMode") } else { UserDefaults.standard.removeObject(forKey: "uiMode") }
        try? "done".write(toFile: directory! + "/DONE", atomically: true, encoding: .utf8)
    }
}
