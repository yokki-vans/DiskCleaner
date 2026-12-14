import Foundation
import SwiftUI
import Observation

/// Режим интерфейса: простой — одна кнопка и понятные слова; Pro — все инструменты.
enum UIMode: String, CaseIterable, Identifiable {
    case simple, pro
    var id: String { rawValue }
    var title: String { self == .simple ? tr("Simple") : "Pro" }
    var sections: [AppSection] { self == .simple ? [.home, .uninstall] : [.overview, .cleanup, .migrate, .uninstall] }
    var start: AppSection { self == .simple ? .home : .overview }
}

enum AppSection: String, CaseIterable, Identifiable {
    case home, overview, cleanup, migrate, uninstall
    var id: String { rawValue }
    func title(_ mode: UIMode) -> String {
        if mode == .simple && self == .uninstall { return tr("Apps") }
        return title
    }
    var title: String {
        switch self {
        case .home: return tr("Home")
        case .overview: return tr("Disk Overview")
        case .cleanup: return tr("Cleanup")
        case .migrate: return tr("Transfer")
        case .uninstall: return tr("Applications")
        }
    }
    var icon: String {
        switch self {
        case .home: return "house"
        case .overview: return "internaldrive"
        case .cleanup: return "sparkles"
        case .migrate: return "externaldrive.connected.to.line.below"
        case .uninstall: return "app.badge.checkmark"
        }
    }
}

/// Запрос на удаление: показывается в окне предпросмотра.
struct DeletionRequest: Identifiable {
    let id = UUID()
    var title: String
    var items: [CleanItem]
    var onFinish: (([CleanResult]) -> Void)?
    /// Простой режим: только Корзина, понятные формулировки, список свёрнут.
    var simple = false
    /// Вызывается, если пользователь очистил Корзину прямо из окна итогов.
    var onTrashEmptied: (() -> Void)?
}

@MainActor @Observable
final class AppState {
    var section: AppSection = UIMode(rawValue: UserDefaults.standard.string(forKey: "uiMode") ?? "")?.start ?? .home
    /// Итог последней очистки в простом режиме — для экрана «Готово».
    var lastSimpleFreed: Int64?
    var volume: VolumeInfo? = VolumeInfo.startup
    var trashSize: Int64?
    var deletion: DeletionRequest?
    var migrationSource: URL?

    func refreshVolume() {
        volume = VolumeInfo.startup
        Task.detached {
            let t = home(".Trash")
            let size = FileManager.default.isReadableFile(atPath: t.path) && (try? FileManager.default.contentsOfDirectory(atPath: t.path)) != nil
                ? DirScanner.size(of: t) : nil
            await MainActor.run { self.trashSize = size }
        }
    }

    func emptyTrash() {
        Trash.empty()
        refreshVolume()
    }
}

enum Trash {
    /// Очистка Корзины через Finder — так же, как это делает пользователь (с учётом всех томов).
    @discardableResult
    static func empty() -> Bool {
        let script = NSAppleScript(source: "tell application \"Finder\" to empty trash")
        var err: NSDictionary?
        script?.executeAndReturnError(&err)
        ActionLog.write("EMPTY TRASH \(err == nil ? "ok" : "\(err!)")")
        return err == nil
    }
}

// MARK: - Обзор

@MainActor @Observable
final class OverviewModel {
    var root: SizeNode?
    var current: SizeNode?
    var scanning = false
    var progressText = ""
    var progressBytes: Int64 = 0
    private var progress: ScanProgress?
    private var timer: Timer?

    var path: [SizeNode] {
        var out: [SizeNode] = []
        var n = current
        while let x = n { out.insert(x, at: 0); if x === root { break }; n = x.parent }
        return out
    }

    func scanHome() { scan(homeURL) { [weak self] node in self?.root = node; self?.current = node } }

    func open(_ node: SizeNode) {
        guard node.isDir else { return }
        if node.childrenLoaded { current = node; return }
        scan(node.url) { [weak self] sub in
            node.children = sub.children
            node.ownSize = sub.ownSize
            node.ownFiles = sub.ownFiles
            node.childrenLoaded = true
            for c in node.children { c.parent = node }
            self?.current = node
        }
    }

    func up() { if let p = current?.parent { current = p } }

    func cancel() { progress?.cancel.set() }

    /// Убирает удалённые узлы из дерева и пересчитывает размеры предков.
    func removed(urls: [URL]) {
        let set = Set(urls.map { $0.path })
        func prune(_ n: SizeNode) -> Int64 {
            var removedBytes: Int64 = 0
            n.children.removeAll { c in
                if set.contains(c.url.path) { removedBytes += c.size; return true }
                return false
            }
            for c in n.children { removedBytes += prune(c) }
            n.size -= removedBytes
            return removedBytes
        }
        if let root { _ = prune(root) }
        current = current // перерисовка
    }

    private func scan(_ url: URL, done: @escaping (SizeNode) -> Void) {
        guard !scanning else { return }
        scanning = true
        let p = ScanProgress()
        progress = p
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            let s = p.snapshot
            MainActor.assumeIsolated {
                self?.progressBytes = s.bytes
                self?.progressText = tr("Files: %1$@ • %2$@", s.files.formatted(), URL(fileURLWithPath: s.current).tildePath)
            }
        }
        Task.detached(priority: .userInitiated) {
            let node = DirScanner.parallelTree(url, maxDepth: 4, progress: p)
            await MainActor.run {
                self.timer?.invalidate()
                self.scanning = false
                if !p.cancel.isSet { done(node) }
            }
        }
    }
}

// MARK: - Очистка

@MainActor @Observable
final class CategoryState: Identifiable {
    let def: CleanCategory
    nonisolated var id: String { def.id }
    var enabled: Bool
    var scanning = false
    var scanned = false
    var items: [CleanItem] = []
    var selected: Set<String> = []
    var note: String?
    var expanded = false

    init(_ def: CleanCategory) {
        self.def = def
        self.enabled = def.defaultEnabled
    }

    var totalSize: Int64 { items.reduce(0) { $0 + $1.size } }
    var selectedItems: [CleanItem] { items.filter { selected.contains($0.id) } }
    var selectedSize: Int64 { selectedItems.reduce(0) { $0 + $1.size } }
}

@MainActor @Observable
final class CleanupModel {
    var categories: [CategoryState] = Categories.all.map { CategoryState($0) }
    var running: Set<String> = []
    private var progress = ScanProgress()

    var isScanning: Bool { categories.contains { $0.scanning } }
    var selectedItems: [CleanItem] { categories.filter { $0.enabled }.flatMap { $0.selectedItems }.filter { liveBlock($0) == nil } }
    var selectedSize: Int64 { selectedItems.reduce(0) { $0 + $1.size } }

    func scanAll() {
        progress = ScanProgress()
        running = RunningApps.runningBundleIDs
        for c in categories { scan(c) }
    }

    func scan(_ c: CategoryState) {
        guard !c.scanning else { return }
        c.scanning = true
        let def = c.def, p = progress
        Task.detached(priority: .userInitiated) {
            let result = def.scan(p)
            await MainActor.run {
                c.items = result.items
                c.note = result.note
                c.selected = Set(result.items.filter { $0.preselected && self.liveBlock($0) == nil }.map { $0.id })
                c.scanning = false
                c.scanned = true
            }
        }
    }

    func cancel() { progress.cancel.set() }

    // MARK: Простой режим

    /// Категории, которые простой режим чистит одной кнопкой: всё пересоздаётся само.
    static let simpleCategories = ["caches", "logs", "browsers", "dev", "ai"]

    /// Только заранее выбранные, не заблокированные, обратимые (в Корзину) элементы без личных папок.
    func simpleItems(_ c: CategoryState) -> [CleanItem] {
        c.items.filter { $0.preselected && !$0.infoOnly && !$0.action.isIrreversible && $0.scope.isEmpty && liveBlock($0) == nil }
    }
    var simpleCategoryStates: [CategoryState] { categories.filter { Self.simpleCategories.contains($0.id) } }
    var simpleAll: [CleanItem] { simpleCategoryStates.flatMap { simpleItems($0) } }
    var simpleSize: Int64 { simpleAll.reduce(0) { $0 + $1.size } }

    /// Что ещё освободится, если закрыть открытые программы (браузеры и т.п.).
    var closeToFree: (names: [String], size: Int64) {
        var names: [String] = [], size: Int64 = 0
        for c in simpleCategoryStates where c.id == "browsers" {
            for i in c.items where i.preselected && !i.closeFirst.isEmpty && i.closeFirst.contains(where: running.contains) {
                if !names.contains(i.closeFirstName) { names.append(i.closeFirstName) }
                size += i.size
            }
        }
        return (names, size)
    }

    func liveBlock(_ item: CleanItem) -> String? {
        if item.infoOnly { return item.detail }
        if let r = item.blockedReason { return r }
        if item.closeFirst.contains(where: running.contains) { return tr("close %@", item.closeFirstName) }
        return nil
    }

    func rescan(ids: Set<String>) {
        running = RunningApps.runningBundleIDs
        for c in categories where ids.contains(c.id) { scan(c) }
    }
}
