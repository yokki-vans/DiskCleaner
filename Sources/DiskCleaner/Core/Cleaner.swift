import Foundation

/// Как удаляется элемент.
enum CleanAction: Hashable {
    /// Файлы и папки: в Корзину или безвозвратно — по выбору пользователя.
    case files([URL])
    /// Внешняя команда (simctl, colima). Корзины для неё нет — всегда необратимо.
    case command(exe: String, args: [String])

    var isIrreversible: Bool {
        if case .command = self { return true }
        return false
    }
}

struct CleanItem: Identifiable, Hashable {
    let id: String
    var title: String
    var detail: String = ""
    var size: Int64
    var action: CleanAction
    /// Выбран ли по умолчанию.
    var preselected: Bool = true
    /// Если задано — элемент нельзя удалить сейчас (браузер открыт, симулятор запущен…).
    var blockedReason: String?
    var scope: SafetyScope = []
    var date: Date?
    /// Только для информации (например Docker Desktop) — удаления нет.
    var infoOnly: Bool = false
    /// Bundle ID приложений, которые должны быть закрыты (проверяется при сканировании и перед удалением).
    var closeFirst: [String] = []
    var closeFirstName: String = ""
    /// Размер неизвестен: macOS не даёт прочитать папку (защита данных приложений).
    var sizeUnknown: Bool = false
    /// Короткая пометка для интерфейса (например «профиль и данные»).
    var tag: String?

    var urls: [URL] {
        if case .files(let u) = action { return u }
        return []
    }

    static func == (a: CleanItem, b: CleanItem) -> Bool { a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(id) }
}

enum DeleteMode: String, CaseIterable, Identifiable {
    case trash, permanent
    var id: String { rawValue }
    var title: String { self == .trash ? tr("Move to Trash") : tr("Delete Permanently") }
}

struct CleanResult: Identifiable {
    let id = UUID()
    let item: CleanItem
    let ok: Bool
    let message: String
}

enum Cleaner {
    /// Предварительная проверка без удаления — для предпросмотра.
    static func precheck(_ item: CleanItem) -> String? {
        if item.infoOnly { return tr("information only") }
        if let r = item.blockedReason { return r }
        if item.closeFirst.contains(where: { RunningApps.isRunning(bundleID: $0) }) {
            return tr("close %@", item.closeFirstName)
        }
        for u in item.urls {
            if let r = SafetyGuard.check(u, scope: item.scope).reason { return r }
        }
        return nil
    }

    /// Выполняет удаление. Каждая проверка безопасности повторяется непосредственно перед действием.
    static func execute(_ items: [CleanItem], mode: DeleteMode, recheck: (CleanItem) -> String?,
                        onProgress: (Int, CleanItem) -> Void,
                        onItemDone: ((CleanResult) -> Void)? = nil) -> [CleanResult] {
        var results: [CleanResult] = [] {
            didSet { if let last = results.last, results.count > oldValue.count { onItemDone?(last) } }
        }
        for (i, item) in items.enumerated() {
            onProgress(i, item)
            if let r = precheck(item) ?? recheck(item) {
                results.append(CleanResult(item: item, ok: false, message: r))
                ActionLog.write("SKIP \(item.title): \(r)")
                continue
            }
            switch item.action {
            case .files(let urls):
                var errors: [String] = []
                for url in urls where FileManager.default.fileExists(atPath: url.path) || url.isSymlink {
                    if url.isDirectory, let git = GitGuard.check(url) {
                        errors.append(git); continue
                    }
                    do {
                        if mode == .trash {
                            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
                        } else {
                            try FileManager.default.removeItem(at: url)
                        }
                        ActionLog.write("\(mode == .trash ? "TRASH" : "DELETE") \(url.path)")
                    } catch {
                        errors.append("\(url.lastPathComponent): \(error.localizedDescription)")
                        ActionLog.write("FAIL \(url.path): \(error.localizedDescription)")
                    }
                }
                results.append(CleanResult(item: item, ok: errors.isEmpty,
                                           message: errors.isEmpty ? (mode == .trash ? tr("moved to Trash") : tr("deleted")) : errors.joined(separator: "; ")))
            case .command(let exe, let args):
                let r = Shell.tool(exe, args)
                ActionLog.write("RUN \(exe) \(args.joined(separator: " ")) → \(r.status)")
                let msg = r.ok ? tr("completed") : (r.err.isEmpty ? r.out : r.err).trimmingCharacters(in: .whitespacesAndNewlines)
                results.append(CleanResult(item: item, ok: r.ok, message: String(msg.prefix(300))))
            }
        }
        return results
    }
}
