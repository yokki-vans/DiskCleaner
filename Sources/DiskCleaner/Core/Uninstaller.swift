import Foundation
import AppKit

struct InstalledApp: Identifiable, Hashable {
    var id: String { url.path }
    let url: URL
    let name: String
    let bundleID: String
    let version: String
    let fromAppStore: Bool
    var size: Int64 = 0
    var lastUsed: Date?

    static func == (a: InstalledApp, b: InstalledApp) -> Bool { a.url == b.url }
    func hash(into h: inout Hasher) { h.combine(url) }

    var icon: NSImage { NSWorkspace.shared.icon(forFile: url.path) }
}

enum Uninstaller {
    static func listApps() -> [InstalledApp] {
        var urls: [URL] = []
        for root in [URL(fileURLWithPath: "/Applications"), home("Applications")] {
            for u in root.children() {
                if u.pathExtension == "app" { urls.append(u) }
                else if u.isDirectory && !u.isSymlink && u.lastPathComponent != "Utilities" {
                    urls += u.children().filter { $0.pathExtension == "app" }
                }
            }
        }
        return urls.compactMap { u in
            guard let b = Bundle(url: u), let bid = b.bundleIdentifier, !bid.hasPrefix("com.apple.") else { return nil }
            let name = (b.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                ?? (b.object(forInfoDictionaryKey: "CFBundleName") as? String) ?? u.deletingPathExtension().lastPathComponent
            let ver = b.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
            let mas = u.appendingPathComponent("Contents/_MASReceipt").exists
            let used = (try? u.resourceValues(forKeys: [.contentAccessDateKey]))?.contentAccessDate
            return InstalledApp(url: u, name: name, bundleID: bid, version: ver, fromAppStore: mas, lastUsed: used)
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Поиск остатков в ~/Library — по bundle ID и (для имён от 4 символов) по точному имени приложения.
    static func leftovers(for app: InstalledApp) -> [CleanItem] {
        let bid = app.bundleID
        let names = Set([app.name, app.url.deletingPathExtension().lastPathComponent].filter { $0.count >= 4 })
        let lib = home("Library")
        var found: [URL] = []

        func add(_ rel: String) {
            let u = lib.appendingPathComponent(rel)
            if FileManager.default.fileExists(atPath: u.path) && !found.contains(u) { found.append(u) }
        }
        let byID = ["Application Support/\(bid)", "Caches/\(bid)", "HTTPStorages/\(bid)", "HTTPStorages/\(bid).binarycookies",
                    "Preferences/\(bid).plist", "Saved Application State/\(bid).savedState", "Containers/\(bid)",
                    "Logs/\(bid)", "WebKit/\(bid)", "Cookies/\(bid).binarycookies", "Application Scripts/\(bid)",
                    "Caches/com.plausiblelabs.crashreporter.data/\(bid)", "Caches/\(bid).ShipIt"]
        byID.forEach(add)
        for n in names {
            ["Application Support/\(n)", "Caches/\(n)", "Logs/\(n)"].forEach(add)
        }
        // Вложенные папки производителя: Application Support/Google/Chrome, Caches/Google/Chrome
        let parts = bid.split(separator: ".").map(String.init)
        if parts.count >= 3 {
            let vendor = parts[1]
            for base in ["Application Support", "Caches", "Logs"] {
                for vdir in lib.appendingPathComponent(base).children() where vdir.lastPathComponent.caseInsensitiveCompare(vendor) == .orderedSame {
                    for n in names { add("\(base)/\(vdir.lastPathComponent)/\(n)") }
                    add("\(base)/\(vdir.lastPathComponent)/\(parts[2])")
                }
            }
        }
        // Шаблоны: ByHost-настройки, LaunchAgents, Group Containers
        for u in lib.appendingPathComponent("Preferences/ByHost").children() where u.lastPathComponent.hasPrefix(bid + ".") {
            found.append(u)
        }
        for u in lib.appendingPathComponent("LaunchAgents").children() where u.lastPathComponent.hasPrefix(bid) {
            found.append(u)
        }
        for u in lib.appendingPathComponent("Group Containers").children() {
            let n = u.lastPathComponent
            if n.hasSuffix("." + bid) || n == bid { found.append(u) }
        }
        for u in lib.appendingPathComponent("Logs/DiagnosticReports").children() {
            if names.contains(where: { u.lastPathComponent.hasPrefix($0 + "_") || u.lastPathComponent.hasPrefix($0 + "-") }) { found.append(u) }
        }

        return found.map { u in
            var it = CleanItem(id: u.path, title: u.lastPathComponent, detail: u.tildePath,
                               size: DirScanner.size(of: u), action: .files([u]), scope: [.appLeftovers], date: u.modificationDate)
            if u.path.contains("/Application Support/") || u.path.contains("/Containers/") { it.tag = tr("profile and data") }
            if u.isDirectory && (try? FileManager.default.contentsOfDirectory(atPath: u.path)) == nil {
                it.sizeUnknown = true
                it.detail += tr(" · folder access restricted by macOS")
            }
            return it
        }.sorted { $0.size > $1.size }
    }

    static func appItem(_ app: InstalledApp) -> CleanItem {
        var it = CleanItem(id: app.url.path, title: "\(app.name).app", detail: app.url.path, size: app.size,
                           action: .files([app.url]), scope: [.applications])
        it.closeFirst = [app.bundleID]
        it.closeFirstName = app.name
        if !FileManager.default.isWritableFile(atPath: app.url.deletingLastPathComponent().path) || !FileManager.default.isDeletableFile(atPath: app.url.path) {
            it.detail += tr("  (use Finder if administrator approval is required)")
        }
        return it
    }
}
