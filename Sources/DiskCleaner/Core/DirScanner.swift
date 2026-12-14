import Foundation
import Darwin

/// Узел дерева размеров (папка или крупный файл).
final class SizeNode: Identifiable, @unchecked Sendable {
    let id = UUID()
    let url: URL
    let name: String
    let isDir: Bool
    /// Байты файлов, лежащих прямо в этой папке (и глубже границы детализации).
    var ownSize: Int64 = 0
    var ownFiles: Int = 0
    /// Итоговый размер с учётом детей.
    var size: Int64 = 0
    var fileCount: Int = 0
    var children: [SizeNode] = []
    /// Известны ли дети (или узел глубже границы детализации и нужно досканировать).
    var childrenLoaded = false
    var unreadable = 0
    weak var parent: SizeNode?

    init(url: URL, isDir: Bool) {
        self.url = url
        self.name = url.lastPathComponent
        self.isDir = isDir
    }

    func finalize() {
        var s = ownSize, c = ownFiles
        for ch in children {
            ch.parent = self
            ch.finalize()
            s += ch.size
            c += ch.fileCount
        }
        size = s
        fileCount = c
        children.sort { $0.size > $1.size }
    }
}

enum DirScanner {
    /// Порог, начиная с которого файл показывается в дереве отдельным узлом.
    static let bigFile: Int64 = 20 * 1024 * 1024

    /// Быстрый подсчёт занятого места (как `du`): блоки на диске, жёсткие ссылки учитываются один раз.
    static func size(of url: URL, progress: ScanProgress? = nil) -> Int64 {
        var total: Int64 = 0
        walk(url, progress: progress) { _, _, bytes, _ in total += bytes }
        return total
    }

    /// Обход fts. callback(level, path, bytes, info).
    private static func walk(_ root: URL, progress: ScanProgress?, visit: (Int, UnsafeMutablePointer<FTSENT>, Int64, Int32) -> Void) {
        guard let cpath = strdup(root.path) else { return }
        defer { free(cpath) }
        var paths: [UnsafeMutablePointer<CChar>?] = [cpath, nil]
        guard let fts = fts_open(&paths, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else { return }
        defer { fts_close(fts) }
        var seenInodes = Set<UInt64>()
        var pendingBytes: Int64 = 0, pendingFiles = 0
        while let ent = fts_read(fts) {
            if let progress, progress.cancel.isSet { break }
            let info = Int32(ent.pointee.fts_info)
            var bytes: Int64 = 0
            switch info {
            case FTS_D, FTS_F, FTS_SL, FTS_SLNONE, FTS_DEFAULT:
                if let st = ent.pointee.fts_statp {
                    if info != FTS_D && st.pointee.st_nlink > 1 {
                        let key = UInt64(UInt32(bitPattern: st.pointee.st_dev)) << 40 ^ UInt64(st.pointee.st_ino)
                        if !seenInodes.insert(key).inserted { break }
                    }
                    bytes = Int64(st.pointee.st_blocks) * 512
                }
            default:
                break
            }
            if info != FTS_D { pendingFiles += info == FTS_DP ? 0 : 1 }
            pendingBytes += bytes
            if pendingFiles >= 2000, let progress {
                progress.add(bytes: pendingBytes, files: pendingFiles)
                progress.setCurrent(String(cString: ent.pointee.fts_path))
                pendingBytes = 0; pendingFiles = 0
            }
            visit(Int(ent.pointee.fts_level), ent, bytes, info)
        }
        progress?.add(bytes: pendingBytes, files: pendingFiles)
    }

    /// Строит дерево папок до глубины `maxDepth` относительно `root`.
    static func tree(_ root: URL, maxDepth: Int, progress: ScanProgress? = nil) -> SizeNode {
        let rootNode = SizeNode(url: root, isDir: root.isDirectory)
        var stack: [SizeNode] = [rootNode]
        walk(root, progress: progress) { level, ent, bytes, info in
            switch info {
            case FTS_D:
                if level > 0 && level <= maxDepth {
                    let node = SizeNode(url: URL(fileURLWithPath: String(cString: ent.pointee.fts_path), isDirectory: true), isDir: true)
                    node.childrenLoaded = level < maxDepth
                    stack.last!.children.append(node)
                    stack.append(node)
                }
                stack.last!.ownSize += bytes
            case FTS_DP:
                if level > 0 && level <= maxDepth { stack.removeLast() }
            case FTS_DNR, FTS_ERR, FTS_NS:
                stack.last!.unreadable += 1
            default:
                if level > 0 && level <= maxDepth && bytes >= bigFile {
                    let f = SizeNode(url: URL(fileURLWithPath: String(cString: ent.pointee.fts_path)), isDir: false)
                    f.ownSize = bytes; f.ownFiles = 1; f.childrenLoaded = true
                    stack.last!.children.append(f)
                } else {
                    stack.last!.ownSize += bytes
                    stack.last!.ownFiles += 1
                }
            }
        }
        rootNode.childrenLoaded = true
        rootNode.finalize()
        return rootNode
    }

    /// Параллельное построение дерева: каждый подкаталог первого и второго уровня сканируется отдельным потоком.
    static func parallelTree(_ root: URL, maxDepth: Int = 4, progress: ScanProgress) -> SizeNode {
        let rootNode = SizeNode(url: root, isDir: true)
        rootNode.childrenLoaded = true
        // Единицы работы: (родительский узел, путь, глубина узла)
        struct Unit { let parent: SizeNode; let url: URL; let depth: Int }
        var units: [Unit] = []
        let lock = NSLock()

        func entries(_ url: URL) -> [(URL, Bool, Bool)] {
            let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .isVolumeKey]
            let list = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: keys, options: [])) ?? []
            return list.map { u in
                let v = try? u.resourceValues(forKeys: Set(keys))
                let isDir = (v?.isDirectory ?? false) && !(v?.isSymbolicLink ?? false)
                return (u, isDir, v?.isVolume ?? false)
            }
        }

        for (u1, isDir1, isVol) in entries(root) where !isVol {
            if isDir1 && maxDepth >= 2 {
                let n1 = SizeNode(url: u1, isDir: true)
                n1.childrenLoaded = true
                rootNode.children.append(n1)
                for (u2, isDir2, _) in entries(u1) {
                    if isDir2 { units.append(Unit(parent: n1, url: u2, depth: maxDepth - 2)) }
                    else { units.append(Unit(parent: n1, url: u2, depth: 0)) }
                }
            } else {
                units.append(Unit(parent: rootNode, url: u1, depth: isDir1 ? maxDepth - 1 : 0))
            }
        }

        DispatchQueue.concurrentPerform(iterations: units.count) { i in
            if progress.cancel.isSet { return }
            let unit = units[i]
            let sub = tree(unit.url, maxDepth: unit.depth, progress: progress)
            let node: SizeNode
            if sub.isDir {
                node = sub
                node.childrenLoaded = unit.depth > 0
            } else {
                // Файл: крупный — отдельным узлом, мелкий — в «файлы папки»
                if sub.size >= bigFile { node = sub } else {
                    lock.lock(); unit.parent.ownSize += sub.size; unit.parent.ownFiles += 1; lock.unlock()
                    return
                }
            }
            lock.lock(); unit.parent.children.append(node); lock.unlock()
        }
        rootNode.finalize()
        return rootNode
    }
}

// MARK: - Сведения о томах

struct VolumeInfo: Identifiable, Hashable {
    var id: String { url.path }
    let url: URL
    let name: String
    let total: Int64
    let available: Int64
    let availableImportant: Int64
    let fsType: String
    let isInternal: Bool
    let isRemovable: Bool
    let isReadOnly: Bool

    var used: Int64 { total - available }
    /// exFAT/FAT не поддерживают символьные ссылки и права Unix.
    var lacksUnixSemantics: Bool { ["exfat", "msdos", "ntfs"].contains(fsType.lowercased()) }
    var isFAT32: Bool { fsType.lowercased() == "msdos" }

    static func load(_ url: URL) -> VolumeInfo? {
        let keys: Set<URLResourceKey> = [.volumeNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityKey,
                                         .volumeAvailableCapacityForImportantUsageKey, .volumeIsInternalKey,
                                         .volumeIsRemovableKey, .volumeIsReadOnlyKey, .volumeIsEjectableKey]
        guard let v = try? url.resourceValues(forKeys: keys) else { return nil }
        var fs = "?"
        var st = statfs()
        if statfs(url.path, &st) == 0 {
            fs = withUnsafePointer(to: &st.f_fstypename) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MFSTYPENAMELEN)) { String(cString: $0) }
            }
        }
        return VolumeInfo(url: url,
                          name: v.volumeName ?? url.lastPathComponent,
                          total: Int64(v.volumeTotalCapacity ?? 0),
                          available: Int64(v.volumeAvailableCapacity ?? 0),
                          availableImportant: v.volumeAvailableCapacityForImportantUsage ?? Int64(v.volumeAvailableCapacity ?? 0),
                          fsType: fs,
                          isInternal: v.volumeIsInternal ?? false,
                          isRemovable: (v.volumeIsRemovable ?? false) || (v.volumeIsEjectable ?? false),
                          isReadOnly: v.volumeIsReadOnly ?? false)
    }

    static var startup: VolumeInfo? { load(URL(fileURLWithPath: "/")) }

    /// Подключённые внешние тома, доступные для записи.
    static var external: [VolumeInfo] {
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: [.skipHiddenVolumes]) ?? []
        return urls.compactMap { load($0) }
            .filter { $0.url.path.hasPrefix("/Volumes/") && !$0.isReadOnly && $0.total > 0 }
    }
}
