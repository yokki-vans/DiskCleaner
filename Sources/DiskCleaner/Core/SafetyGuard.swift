import Foundation

/// Что пользователь явно разрешил для конкретного удаления.
struct SafetyScope: OptionSet, Hashable {
    let rawValue: Int
    /// Documents, Desktop, Downloads, Pictures, Movies, Music — только по явному выбору пользователя.
    static let userContent = SafetyScope(rawValue: 1 << 0)
    /// Preferences, Containers, Group Containers, LaunchAgents, Cookies — только для деинсталлятора.
    static let appLeftovers = SafetyScope(rawValue: 1 << 1)
    /// Приложения в /Applications и ~/Applications.
    static let applications = SafetyScope(rawValue: 1 << 2)
}

enum SafetyVerdict: Equatable {
    case ok
    case blocked(String)

    var reason: String? {
        if case .blocked(let r) = self { return r }
        return nil
    }
}

/// Последний рубеж перед удалением. Проверяется для каждого пути непосредственно перед действием,
/// независимо от того, как элемент попал в список.
enum SafetyGuard {
    /// Никогда не удаляются (сам путь и всё внутри).
    static let alwaysProtected: [String] = [
        "Library/Keychains", "Library/Mobile Documents", "Library/CloudStorage", "Library/Mail",
        "Library/Messages", "Library/Accounts", "Library/Photos", "Library/Calendars",
        "Library/Application Support/AddressBook", "Library/Application Support/MobileSync",
        "Library/Application Support/com.apple.TCC", "Library/Safari", "Library/Passes",
        "Library/IdentityServices", "Library/Sharing", "Library/Suggestions",
        ".ssh", ".gnupg", ".aws", ".kube", ".docker/contexts",
        ".claude/projects", ".codex/worktrees", ".codex/memories", ".codex/private-secrets",
        ".codex/private-backups",
    ]

    /// Сами эти папки удалять нельзя никогда (содержимое — по правилам ниже).
    static let protectedContainers: Set<String> = [
        "", "Library", "Library/Caches", "Library/Logs", "Library/Application Support", "Library/Preferences",
        "Library/Containers", "Library/Group Containers", "Library/Developer", "Library/LaunchAgents",
        "Documents", "Desktop", "Downloads", "Pictures", "Movies", "Music", "Applications", "Public",
        ".Trash", "Developer", ".codex", ".claude", ".config", ".local", ".android", ".colima",
        "Library/Developer/Xcode", "Library/Developer/CoreSimulator", "Library/Developer/CoreSimulator/Devices",
    ]

    static let userContentRoots = ["Documents", "Desktop", "Downloads", "Pictures", "Movies", "Music", "Public"]
    static let appLeftoverRoots = ["Library/Preferences", "Library/Containers", "Library/Group Containers",
                                   "Library/LaunchAgents", "Library/Cookies", "Library/Application Scripts"]

    /// Канонический путь: символьные ссылки в родительских папках раскрываются, последний компонент — нет
    /// (удаляется сама ссылка, а не то, на что она указывает).
    static func canonical(_ url: URL) -> String {
        let std = url.standardizedFileURL
        let parent = std.deletingLastPathComponent().resolvingSymlinksInPath()
        return parent.appendingPathComponent(std.lastPathComponent).path
    }

    static func check(_ url: URL, scope: SafetyScope = []) -> SafetyVerdict {
        let path = canonical(url)
        guard !path.isEmpty, path != "/" else { return .blocked(tr("root directory")) }

        // Приложения
        if path.hasSuffix(".app") {
            let parentDir = (path as NSString).deletingLastPathComponent
            let appDirs = ["/Applications", homePath + "/Applications"]
            if appDirs.contains(where: { parentDir == $0 || parentDir.hasPrefix($0 + "/") }) {
                guard scope.contains(.applications) else { return .blocked(tr("use the uninstaller to remove applications")) }
                if let bid = Bundle(path: path)?.bundleIdentifier, bid.hasPrefix("com.apple.") {
                    return .blocked(tr("Apple system app"))
                }
                return .ok
            }
        }

        guard path.hasPrefix(homePath + "/") else { return .blocked(tr("outside your home folder")) }
        let rel = String(path.dropFirst(homePath.count + 1))

        if protectedContainers.contains(rel) { return .blocked(tr("protected parent folder")) }
        for p in alwaysProtected where rel == p || rel.hasPrefix(p + "/") {
            return .blocked(tr("protected path (~/%@)", p))
        }
        if rel.hasSuffix(".photoslibrary") || rel.contains(".photoslibrary/") { return .blocked(tr("Photos library")) }
        if rel.contains(".keychain") { return .blocked(tr("keychain")) }

        for root in userContentRoots where rel == root || rel.hasPrefix(root + "/") {
            if !scope.contains(.userContent) { return .blocked(tr("manually select items in ~/%@", root)) }
        }
        for root in appLeftoverRoots where rel.hasPrefix(root + "/") {
            if !scope.contains(.appLeftovers) { return .blocked(tr("use the uninstaller to remove app settings")) }
            let name = String(rel.dropFirst(root.count + 1))
            if name.hasPrefix("com.apple.") || name.contains(".com.apple.") { return .blocked(tr("Apple system component data")) }
        }
        return .ok
    }
}

/// Проверка git-репозиториев внутри удаляемой папки: незакоммиченные изменения, незапушенные коммиты,
/// stash и дополнительные worktree блокируют удаление.
enum GitGuard {
    static let skipDirs: Set<String> = ["node_modules", ".build", "DerivedData", ".gradle", ".pio", "Pods"]

    static func findRepos(in root: URL, maxDepth: Int = 4, budget: Int = 40_000) -> [URL] {
        var repos: [URL] = []
        var visited = 0
        func visit(_ dir: URL, depth: Int) {
            guard visited < budget else { return }
            if FileManager.default.fileExists(atPath: dir.appendingPathComponent(".git").path) { repos.append(dir) }
            guard depth < maxDepth else { return }
            let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey]
            guard let items = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys) else { return }
            for item in items {
                visited += 1
                let v = try? item.resourceValues(forKeys: Set(keys))
                guard v?.isDirectory == true, v?.isSymbolicLink != true else { continue }
                let n = item.lastPathComponent
                if n == ".git" || skipDirs.contains(n) { continue }
                visit(item, depth: depth + 1)
            }
        }
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: root.path, isDirectory: &isDir), isDir.boolValue {
            visit(root, depth: 0)
        }
        return repos
    }

    /// Описание незапушенной работы или nil, если репозиторий чист и полностью отправлен.
    static func unpushedWork(repo: URL) -> String? {
        let env = ["GIT_OPTIONAL_LOCKS": "0", "GIT_TERMINAL_PROMPT": "0"]
        // Таймаут: если git не ответил (огромный репозиторий, запрос доступа macOS) — считаем, что проверить не удалось.
        func git(_ args: [String]) -> ShellResult {
            Shell.tool("git", ["-C", repo.path, "-c", "core.fsmonitor=false"] + args, env: env, timeout: 20)
        }
        let name = repo.tildePath

        let status = git(["status", "--porcelain"])
        guard status.ok else { return tr("%1$@: Git status check failed (%2$@)", name, status.err.prefix(80)) }
        if !status.out.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return tr("%@: uncommitted changes", name) }

        let unpushed = git(["log", "--branches", "--not", "--remotes", "--oneline", "-n", "1"])
        if !unpushed.ok { return tr("%@: commit check failed", name) }
        if !unpushed.out.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return tr("%@: unpushed commits", name) }

        let stash = git(["stash", "list", "-n", "1"])
        if !stash.out.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return tr("%@: stashed changes", name) }

        let wt = git(["worktree", "list", "--porcelain"])
        let count = wt.out.components(separatedBy: "\n").filter { $0.hasPrefix("worktree ") }.count
        if count > 1 { return tr("%1$@: additional worktrees (%2$@)", name, count - 1) }
        return nil
    }

    /// Проверка папки перед удалением.
    static func check(_ url: URL) -> String? {
        for repo in findRepos(in: url) {
            if let problem = unpushedWork(repo: repo) { return problem }
        }
        return nil
    }
}
