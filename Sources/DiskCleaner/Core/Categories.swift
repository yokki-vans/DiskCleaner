import Foundation

struct CategoryScan {
    var items: [CleanItem] = []
    var note: String?
}

struct CleanCategory: Identifiable {
    let id: String
    let title: String
    let icon: String
    let summary: String
    let defaultEnabled: Bool
    let scan: @Sendable (ScanProgress) -> CategoryScan
}

// MARK: - Общие помощники

private let fm = FileManager.default

/// Считает размеры элементов параллельно.
private func measure(_ items: [CleanItem], progress: ScanProgress) -> [CleanItem] {
    var result = items
    let lock = NSLock()
    DispatchQueue.concurrentPerform(iterations: items.count) { i in
        if progress.cancel.isSet { return }
        let total = items[i].urls.reduce(Int64(0)) { $0 + DirScanner.size(of: $1, progress: progress) }
        lock.lock(); result[i].size = total; lock.unlock()
    }
    return result
}

private func fileItem(_ url: URL, title: String? = nil, detail: String? = nil, preselected: Bool = true,
                      scope: SafetyScope = []) -> CleanItem {
    CleanItem(id: url.path, title: title ?? url.lastPathComponent, detail: detail ?? url.tildePath,
              size: 0, action: .files([url]), preselected: preselected, scope: scope, date: url.modificationDate)
}

private func dropEmpty(_ items: [CleanItem]) -> [CleanItem] {
    items.filter { $0.size >= 4096 || $0.infoOnly || $0.action.isIrreversible }.sorted { $0.size > $1.size }
}

// MARK: - Браузеры

struct BrowserDef {
    let name: String
    let bundleIDs: [String]
    let caches: [String]          // относительно ~/Library/Caches
    let profileRoot: String?      // Chromium: относительно ~/Library/Application Support
}

let browsers: [BrowserDef] = [
    BrowserDef(name: "Google Chrome", bundleIDs: ["com.google.Chrome"], caches: ["Google/Chrome", "com.google.Chrome"], profileRoot: "Google/Chrome"),
    BrowserDef(name: "Microsoft Edge", bundleIDs: ["com.microsoft.edgemac"], caches: ["Microsoft Edge", "com.microsoft.edgemac"], profileRoot: "Microsoft Edge"),
    BrowserDef(name: "Brave", bundleIDs: ["com.brave.Browser"], caches: ["BraveSoftware/Brave-Browser", "com.brave.Browser"], profileRoot: "BraveSoftware/Brave-Browser"),
    BrowserDef(name: "Arc", bundleIDs: ["company.thebrowser.Browser"], caches: ["Arc", "company.thebrowser.Browser"], profileRoot: "Arc/User Data"),
    BrowserDef(name: "Vivaldi", bundleIDs: ["com.vivaldi.Vivaldi"], caches: ["Vivaldi", "com.vivaldi.Vivaldi"], profileRoot: "Vivaldi"),
    BrowserDef(name: "Opera", bundleIDs: ["com.operasoftware.Opera"], caches: ["com.operasoftware.Opera"], profileRoot: nil),
    BrowserDef(name: tr("Yandex Browser"), bundleIDs: ["ru.yandex.desktop.yandex-browser"], caches: ["Yandex/YandexBrowser", "ru.yandex.desktop.yandex-browser"], profileRoot: "Yandex/YandexBrowser"),
    BrowserDef(name: "Firefox", bundleIDs: ["org.mozilla.firefox"], caches: ["Firefox", "Mozilla", "org.mozilla.firefox"], profileRoot: nil),
    BrowserDef(name: "Safari", bundleIDs: ["com.apple.Safari"], caches: ["com.apple.Safari", "com.apple.WebKit.Networking", "com.apple.WebKit.WebContent"], profileRoot: nil),
]

/// Имена в ~/Library/Caches, которые обрабатываются другими категориями или не трогаются.
private var cachesHandledElsewhere: Set<String> {
    var s: Set<String> = ["Homebrew", "pip", "Yarn", "pnpm", "CloudKit", "com.apple.HomeKit", "FamilyCircle",
                          "com.apple.findmy.fmipcore", "com.apple.findmy.fmfcore", "GeoServices", "com.apple.containermanagerd",
                          "com.apple.ap.adprivacyd", "com.apple.nsurlsessiond", "DiskCleaner", "com.vans.DiskCleaner",
                          "Google", "Microsoft Edge", "BraveSoftware", "Yandex", "Mozilla"]
    for b in browsers { for c in b.caches { s.insert(c.components(separatedBy: "/")[0]) } }
    return s
}

// MARK: - Категории

enum Categories {
    static let all: [CleanCategory] = [userCaches, logs, browserCaches, devJunk, simulators, android, vms, aiAgents, downloads]

    // 1. Пользовательские кэши
    static let userCaches = CleanCategory(
        id: "caches", title: tr("App Caches"), icon: "archivebox",
        summary: tr("Apps recreate files in ~/Library/Caches as needed. Apple caches are deselected by default."),
        defaultEnabled: true
    ) { progress in
        let root = home("Library/Caches")
        let skip = cachesHandledElsewhere
        let running = RunningApps.runningBundleIDs
        var items: [CleanItem] = []
        for u in root.children() {
            let name = u.lastPathComponent
            if skip.contains(name) || name.hasPrefix(".") { continue }
            var item = fileItem(u, preselected: !name.hasPrefix("com.apple."))
            if running.contains(name) {
                item.closeFirst = [name]
                item.closeFirstName = tr("the %@ app", name)
            }
            items.append(item)
        }
        let measured = measure(items, progress: progress)
        return CategoryScan(items: dropEmpty(measured),
                            note: items.isEmpty ? tr("Access to ~/Library/Caches is unavailable") : nil)
    }

    // 2. Логи
    static let logs = CleanCategory(
        id: "logs", title: tr("Logs & Crash Reports"), icon: "doc.text",
        summary: tr("Diagnostic logs in ~/Library/Logs, including DiagnosticReports."),
        defaultEnabled: true
    ) { progress in
        var items: [CleanItem] = []
        let root = home("Library/Logs")
        for u in root.children() where u.lastPathComponent != "DiskCleaner" && u.lastPathComponent != "DiagnosticReports" {
            items.append(fileItem(u))
        }
        for u in home("Library/Logs/DiagnosticReports").children() {
            items.append(fileItem(u, title: tr("Crash report: %@", u.lastPathComponent)))
        }
        return CategoryScan(items: dropEmpty(measure(items, progress: progress)))
    }

    // 3. Браузеры
    static let browserCaches = CleanCategory(
        id: "browsers", title: tr("Browser Caches"), icon: "globe",
        summary: tr("Clears cached files from closed browsers and preserves history, passwords, and cookies."),
        defaultEnabled: true
    ) { progress in
        var items: [CleanItem] = []
        for b in browsers {
            var urls: [URL] = b.caches.map { home("Library/Caches").appendingPathComponent($0) }
            if let pr = b.profileRoot {
                let root = home("Library/Application Support").appendingPathComponent(pr)
                let profiles = root.children().filter {
                    let n = $0.lastPathComponent
                    return n == "Default" || n.hasPrefix("Profile ") || n == "Guest Profile" || n == "System Profile"
                }
                for p in profiles {
                    for sub in ["Cache", "Code Cache", "GPUCache", "Service Worker/CacheStorage", "Service Worker/ScriptCache", "DawnGraphiteCache", "DawnWebGPUCache"] {
                        urls.append(p.appendingPathComponent(sub))
                    }
                }
                urls.append(root.appendingPathComponent("ShaderCache"))
                urls.append(root.appendingPathComponent("GrShaderCache"))
            }
            urls = urls.filter { $0.exists }
            guard !urls.isEmpty else { continue }
            var item = CleanItem(id: "browser:\(b.name)", title: b.name, detail: tr("Cache folders: %@", urls.count),
                                 size: 0, action: .files(urls))
            item.closeFirst = b.bundleIDs
            item.closeFirstName = b.name
            items.append(item)
        }
        return CategoryScan(items: dropEmpty(measure(items, progress: progress)))
    }

    // 4. Мусор разработки
    static let devJunk = CleanCategory(
        id: "dev", title: tr("Developer Files"), icon: "hammer",
        summary: tr("Rebuildable files such as DerivedData, node_modules, build folders, and package manager caches."),
        defaultEnabled: true
    ) { progress in
        var items: [CleanItem] = []
        // Глобальные кэши
        let globals: [(String, String, Bool)] = [
            ("Library/Developer/Xcode/DerivedData", "Xcode DerivedData", true),
            ("Library/Developer/Xcode/iOS DeviceSupport", tr("Xcode iOS DeviceSupport (device symbols)"), false),
            ("Library/Developer/Xcode/watchOS DeviceSupport", "Xcode watchOS DeviceSupport", false),
            ("Library/Developer/CoreSimulator/Caches", tr("Simulator caches (dyld)"), true),
            (".gradle/caches", "Gradle caches", true),
            (".gradle/wrapper/dists", tr("Gradle wrapper (distributions)"), false),
            (".npm/_cacache", "npm cache", true),
            ("Library/Caches/pip", "pip cache", true),
            (".cache/pip", "pip cache (~/.cache)", true),
            ("Library/Caches/Homebrew", "Homebrew cache", true),
            ("Library/Caches/Yarn", "Yarn cache", true),
            ("Library/pnpm/store", "pnpm store", false),
            (".cargo/registry/cache", "Cargo registry cache", true),
            (".platformio/.cache", "PlatformIO cache", true),
            ("Library/Caches/org.swift.swiftpm", "SwiftPM cache", true),
            (".m2/repository", "Maven repository", false),
            (".nuget/packages", "NuGet packages", false),
        ]
        for (rel, title, pre) in globals {
            let u = home(rel)
            if u.exists { items.append(fileItem(u, title: title, preselected: pre)) }
        }
        // Проектные папки сборки
        items += findProjectJunk(progress: progress)
        var measured = dropEmpty(measure(items, progress: progress))
        // Папки с git-репозиторием внутри, где есть несохранённая работа, отмечаем сразу — чтобы суммы были честными.
        for i in measured.indices where !progress.cancel.isSet {
            // Папки в Documents/Desktop не проверяем при сканировании (они и так не выбраны) — проверит окно подтверждения.
            guard measured[i].scope.isEmpty, let u = measured[i].urls.first, u.isDirectory,
                  let problem = GitGuard.check(u) else { continue }
            measured[i].blockedReason = "git: \(problem)"
        }
        return CategoryScan(items: measured,
                            note: tr("Scans up to seven levels in your home folder. Build folders in Documents and Desktop require manual selection."))
    }

    /// Поиск node_modules/build/dist/.pio/... рядом с файлами проекта.
    static func findProjectJunk(progress: ScanProgress) -> [CleanItem] {
        let rules: [(dir: String, markers: [String], label: String)] = [
            ("node_modules", ["package.json"], "node_modules"),
            (".pio", ["platformio.ini"], "PlatformIO .pio"),
            ("build", ["build.gradle", "build.gradle.kts", "CMakeLists.txt", "sdkconfig", "package.json", "pyproject.toml", "setup.py", "platformio.ini"], "build"),
            ("dist", ["package.json", "pyproject.toml", "setup.py"], "dist"),
            (".build", ["Package.swift"], "SwiftPM .build"),
            ("target", ["Cargo.toml"], "Rust target"),
            (".gradle", ["build.gradle", "build.gradle.kts", "settings.gradle", "settings.gradle.kts"], "Gradle .gradle"),
            (".next", ["package.json"], "Next.js .next"),
            (".nuxt", ["package.json"], "Nuxt .nuxt"),
            (".turbo", ["package.json"], ".turbo"),
            ("DerivedData", [], "DerivedData"),
            ("managed_components", ["sdkconfig"], "ESP-IDF managed_components"),
        ]
        let byName = Dictionary(grouping: rules, by: { $0.dir })
        let skipTop: Set<String> = ["Library", "Pictures", "Music", "Movies", "Applications", "Public", ".Trash"]
        var found: [CleanItem] = []
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey]

        func visit(_ dir: URL, depth: Int) {
            if progress.cancel.isSet || depth > 7 { return }
            guard let entries = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys, options: []) else { return }
            let names = Set(entries.map { $0.lastPathComponent })
            for e in entries {
                guard let v = try? e.resourceValues(forKeys: Set(keys)), v.isDirectory == true,
                      v.isSymbolicLink != true, v.isPackage != true else { continue }
                let n = e.lastPathComponent
                if let rs = byName[n], let rule = rs.first(where: { $0.markers.isEmpty || $0.markers.contains(where: names.contains) }) {
                    let rel = e.path.dropFirst(homePath.count + 1)
                    let inUserContent = SafetyGuard.userContentRoots.contains { rel.hasPrefix($0 + "/") }
                    var item = fileItem(e, title: "\(rule.label) — \(dir.lastPathComponent)", detail: e.tildePath,
                                        preselected: !inUserContent, scope: inUserContent ? [.userContent] : [])
                    if inUserContent { item.detail += tr("  (in %@, select manually)", rel.components(separatedBy: "/")[0]) }
                    found.append(item)
                    continue // внутрь не идём
                }
                if n.hasPrefix(".") || n == "node_modules" { continue }
                if depth == 0 && skipTop.contains(n) { continue }
                visit(e, depth: depth + 1)
            }
        }
        visit(homeURL, depth: 0)
        // Вложенные (например build внутри node_modules) уже исключены — внутрь найденных не заходим.
        return found
    }

    // 5. Симуляторы iOS
    static let simulators = CleanCategory(
        id: "simulators", title: tr("iOS Simulators & Runtimes"), icon: "iphone",
        summary: tr("Deletes inactive simulators and runtimes permanently using xcrun simctl."),
        defaultEnabled: false
    ) { progress in
        guard Shell.exists("xcrun") else { return CategoryScan(note: tr("Xcode is unavailable")) }
        var items: [CleanItem] = []
        let devicesRoot = home("Library/Developer/CoreSimulator/Devices")
        let r = Shell.tool("xcrun", ["simctl", "list", "devices", "--json"])
        var unavailable: [URL] = []
        if let data = r.out.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let devices = json["devices"] as? [String: [[String: Any]]] {
            for (runtime, list) in devices {
                let rtName = runtime.replacingOccurrences(of: "com.apple.CoreSimulator.SimRuntime.", with: "")
                    .replacingOccurrences(of: "-", with: ".").replacingOccurrences(of: "iOS.", with: "iOS ")
                for d in list {
                    guard let udid = d["udid"] as? String, let name = d["name"] as? String else { continue }
                    let dir = devicesRoot.appendingPathComponent(udid)
                    let state = d["state"] as? String ?? ""
                    let available = d["isAvailable"] as? Bool ?? true
                    if !available { unavailable.append(dir); continue }
                    var item = CleanItem(id: "sim:\(udid)", title: "\(name) (\(rtName))",
                                         detail: tr("Device • %1$@ • %2$@…", state, udid.prefix(8)), size: 0,
                                         action: .command(exe: "xcrun", args: ["simctl", "delete", udid]),
                                         preselected: false, date: dir.modificationDate)
                    if state == "Booted" { item.blockedReason = tr("simulator is running") }
                    item.size = DirScanner.size(of: dir, progress: progress)
                    items.append(item)
                }
            }
        }
        if !unavailable.isEmpty {
            let size = unavailable.reduce(Int64(0)) { $0 + DirScanner.size(of: $1, progress: progress) }
            items.append(CleanItem(id: "sim:unavailable", title: tr("Unavailable simulators (%@)", unavailable.count),
                                   detail: tr("Devices with missing runtimes (xcrun simctl delete unavailable)"),
                                   size: size, action: .command(exe: "xcrun", args: ["simctl", "delete", "unavailable"])))
        }
        // Runtime'ы
        let rr = Shell.tool("xcrun", ["simctl", "runtime", "list", "--json"])
        if let data = rr.out.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: [String: Any]] {
            for (ident, rt) in json {
                let version = rt["version"] as? String ?? "?"
                let platformID = (rt["platformIdentifier"] as? String ?? "").replacingOccurrences(of: "com.apple.platform.", with: "")
                let platform = ["iphonesimulator": "iOS", "appletvsimulator": "tvOS", "watchsimulator": "watchOS",
                                "xrsimulator": "visionOS"][platformID] ?? platformID
                let deletable = rt["deletable"] as? Bool ?? false
                var size = (rt["sizeBytes"] as? NSNumber)?.int64Value ?? 0
                if size == 0, let p = rt["path"] as? String {
                    let attrs = try? fm.attributesOfItem(atPath: p)
                    size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
                }
                var lastUsed: Date?
                if let s = rt["lastUsedAt"] as? String { lastUsed = ISO8601DateFormatter().date(from: s) }
                var item = CleanItem(id: "runtime:\(ident)", title: "Runtime \(platform) \(version)",
                                     detail: tr("Last used: %@. macOS removes files in /System/Library/AssetsV2, sometimes after a restart.", lastUsed.map { Fmt.date.string(from: $0) } ?? tr("no data")),
                                     size: size, action: .command(exe: "xcrun", args: ["simctl", "runtime", "delete", ident]),
                                     preselected: false, date: lastUsed)
                if !deletable { item.blockedReason = tr("this runtime is built into Xcode") }
                items.append(item)
            }
        }
        return CategoryScan(items: items.sorted { $0.size > $1.size },
                            note: tr("To recover removed simulators or runtimes, download them again in Xcode."))
    }

    // 6. Android
    static let android = CleanCategory(
        id: "android", title: tr("Android Emulators & Images"), icon: "smartphone",
        summary: tr("Includes AVDs in ~/.android/avd and SDK system images. Running emulators are skipped."),
        defaultEnabled: false
    ) { progress in
        var items: [CleanItem] = []
        // multiinstance.lock лежит в .avd постоянно, поэтому проверяем живые процессы эмулятора
        let emulatorCommands = Shell.run("/bin/ps", ["-axo", "command"]).out.split(separator: "\n")
            .map(String.init).filter { $0.contains("qemu-system") || $0.contains("/emulator/emulator") }
        let avdRoot = home(".android/avd")
        for avd in avdRoot.children() where avd.pathExtension == "avd" {
            let name = avd.deletingPathExtension().lastPathComponent
            let ini = avdRoot.appendingPathComponent("\(name).ini")
            var urls = [avd]
            if ini.exists { urls.append(ini) }
            var item = CleanItem(id: "avd:\(name)", title: "AVD \(name)", detail: avd.tildePath, size: 0,
                                 action: .files(urls), preselected: false, date: avd.modificationDate)
            if avd.isSymlink {
                let target = (try? FileManager.default.destinationOfSymbolicLink(atPath: avd.path)) ?? "?"
                item.detail = tr("Link to %@", target) + (avd.exists ? "" : tr(" (drive disconnected)"))
                if !avd.exists { item.blockedReason = tr("emulator is on a disconnected drive") }
            }
            if emulatorCommands.contains(where: { $0.contains("@\(name)") || $0.contains("-avd \(name)") }) {
                item.blockedReason = tr("emulator is running")
            }
            items.append(item)
        }
        // .ini без папки — мусор. Ссылка .avd (даже на неподключённый диск) считается папкой: такой .ini не трогаем.
        for ini in avdRoot.children() where ini.pathExtension == "ini" {
            let avd = avdRoot.appendingPathComponent(ini.deletingPathExtension().lastPathComponent + ".avd")
            if !avd.exists && !avd.isSymlink {
                items.append(fileItem(ini, title: tr("Orphaned file: %@", ini.lastPathComponent)))
            }
        }
        let images = home("Library/Android/sdk/system-images")
        for api in images.children() {
            for variant in api.children() {
                for abi in variant.children() where abi.isDirectory {
                    items.append(fileItem(abi, title: tr("Image: %1$@ / %2$@ / %3$@", api.lastPathComponent, variant.lastPathComponent, abi.lastPathComponent),
                                          preselected: false))
                }
            }
        }
        return CategoryScan(items: dropEmpty(measure(items, progress: progress)))
    }

    // 7. Виртуальные машины
    static let vms = CleanCategory(
        id: "vms", title: tr("Colima & Docker VMs"), icon: "shippingbox",
        summary: tr("The colima delete command removes the profile and all containers and images in it."),
        defaultEnabled: false
    ) { progress in
        var items: [CleanItem] = []
        if Shell.exists("colima") {
            let r = Shell.tool("colima", ["list", "--json"])
            for line in r.out.split(separator: "\n") {
                guard let data = line.data(using: .utf8),
                      let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let name = j["name"] as? String else { continue }
                let status = j["status"] as? String ?? ""
                let lima = name == "default" ? "colima" : "colima-\(name)"
                let dirs = [home(".colima/_lima/\(lima)"), home(".colima/_lima/_disks/\(lima)"), home(".colima/\(name)")]
                let size = dirs.reduce(Int64(0)) { $0 + ($1.exists ? DirScanner.size(of: $1, progress: progress) : 0) }
                var item = CleanItem(id: "colima:\(name)", title: "Colima: \(name)",
                                     detail: tr("%1$@ • %2$@ • disk up to %3$@", status, j["runtime"] as? String ?? "", Fmt.bytes((j["disk"] as? NSNumber)?.int64Value ?? 0)),
                                     size: size, action: .command(exe: "colima", args: ["delete", "--force", "--data", "--profile", name]),
                                     preselected: false)
                if status.lowercased() == "running" { item.blockedReason = tr("VM is running. First run colima stop -p %@", name) }
                items.append(item)
            }
        }
        let dockerRaw = home("Library/Containers/com.docker.docker/Data/vms")
        if dockerRaw.exists {
            items.append(CleanItem(id: "docker-desktop", title: tr("Docker Desktop (VM disk)"),
                                   detail: tr("Open Docker Desktop and choose Troubleshoot → Clean / Purge data"),
                                   size: DirScanner.size(of: dockerRaw, progress: progress), action: .files([]),
                                   preselected: false, infoOnly: true))
        }
        return CategoryScan(items: items.sorted { $0.size > $1.size },
                            note: items.isEmpty ? tr("Colima and Docker Desktop are unavailable") : nil)
    }

    // 8. AI-агенты
    static let aiAgents = CleanCategory(
        id: "ai", title: tr("Temporary AI Agent Files"), icon: "sparkles",
        summary: tr("Includes Codex and Gemini temporary folders and Codex sessions over 30 days old. Memory, settings, and worktrees are protected."),
        defaultEnabled: true
    ) { progress in
        var items: [CleanItem] = []
        let codexRunning = RunningApps.isProcessRunning("codex") || RunningApps.isRunning(bundleID: "com.openai.codex")
        for (rel, title) in [(".codex/tmp", "Codex: tmp"), (".codex/shell_snapshots", tr("Codex: shell snapshots")),
                             (".codex/cache", tr("Codex: cache")), (".gemini/tmp", "Gemini: tmp")] {
            let u = home(rel)
            guard u.exists else { continue }
            for child in u.children() {
                var it = fileItem(child, title: "\(title) / \(child.lastPathComponent)")
                if codexRunning && rel.hasPrefix(".codex") && rel != ".codex/cache" { it.blockedReason = tr("Codex is running") }
                items.append(it)
            }
        }
        // Старые сессии: ~/.codex/sessions/YYYY/MM/DD — по дням, если все файлы дня старше 30 дней
        let cutoff = Date().addingTimeInterval(-30 * 86400)
        for y in home(".codex/sessions").children() {
            for m in y.children() {
                for d in m.children() where d.isDirectory {
                    let newest = d.children().compactMap { $0.modificationDate }.max() ?? .distantPast
                    if newest < cutoff {
                        items.append(fileItem(d, title: tr("Codex sessions: %1$@-%2$@-%3$@", y.lastPathComponent, m.lastPathComponent, d.lastPathComponent),
                                              detail: tr("Deleting conversation history prevents you from resuming these sessions"), preselected: false))
                    }
                }
            }
        }
        let archived = home(".codex/archived_sessions")
        if archived.exists {
            items.append(fileItem(archived, title: tr("Codex: archived sessions"), preselected: false))
        }
        return CategoryScan(items: dropEmpty(measure(items, progress: progress)),
                            note: codexRunning ? tr("Codex is running. Temporary folders will be skipped.") : nil)
    }

    // 9. Загрузки
    static let downloads = CleanCategory(
        id: "downloads", title: tr("Large & Old Downloads"), icon: "arrow.down.circle",
        summary: tr("Files in ~/Downloads over 500 MB, or at least 10 MB and unchanged for 90 days. Select files to include them."),
        defaultEnabled: false
    ) { progress in
        let root = home("Downloads")
        let entries = root.children().filter { !$0.lastPathComponent.hasPrefix(".") }
        var items = entries.map { fileItem($0, preselected: false, scope: [.userContent]) }
        items = measure(items, progress: progress)
        let old = Date().addingTimeInterval(-90 * 86400)
        items = items.filter { it in
            it.size >= 500 * 1_048_576 || (it.size >= 10 * 1_048_576 && (it.date ?? .distantFuture) < old)
        }
        for i in items.indices {
            if let d = items[i].date { items[i].detail = tr("Modified %@", Fmt.date.string(from: d)) }
        }
        return CategoryScan(items: items.sorted { $0.size > $1.size },
                            note: entries.isEmpty ? tr("~/Downloads is empty or inaccessible") : nil)
    }
}
