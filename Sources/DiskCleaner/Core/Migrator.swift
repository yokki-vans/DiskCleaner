import Foundation
import CryptoKit
import Darwin

/// Перенос папки на внешний диск: копирование → проверка → (по желанию) удаление оригинала.
/// На exFAT/FAT нет символьных ссылок и прав Unix, поэтому бандлы и папки со ссылками упаковываются в tar.
enum Migrator {
    static let bundleExtensions: Set<String> = ["app", "xcarchive", "framework", "bundle", "plugin", "appex", "kext",
                                                "photoslibrary", "musiclibrary", "fcpbundle", "logicx", "dSYM", "xcframework", "sparsebundle"]

    struct SourceInfo {
        var size: Int64 = 0           // занято на диске
        var logicalBytes: Int64 = 0   // сумма длин файлов
        var files = 0
        var symlinks = 0
        var bundles: [String] = []
        var largestFile: Int64 = 0
    }

    enum Method: Equatable {
        case copy          // ditto, структура сохраняется
        case tar(String)   // упаковка в один архив, причина
        var title: String {
            switch self {
            case .copy: return tr("Copy folder (ditto)")
            case .tar: return tr("Create a TAR archive")
            }
        }
    }

    struct Entry { let rel: String; let kind: Kind; let size: Int64; let link: String? ; enum Kind { case file, symlink } }

    /// Перечисляет файлы и ссылки (относительные пути — от родителя источника, т.е. начинаются с имени папки).
    static func enumerate(_ src: URL, cancel: Flag? = nil) -> [Entry] {
        var out: [Entry] = []
        guard let cpath = strdup(src.path) else { return out }
        defer { free(cpath) }
        var paths: [UnsafeMutablePointer<CChar>?] = [cpath, nil]
        guard let fts = fts_open(&paths, FTS_PHYSICAL | FTS_NOCHDIR, nil) else { return out }
        defer { fts_close(fts) }
        let base = src.deletingLastPathComponent().path
        let prefixLen = base == "/" ? 1 : base.count + 1
        while let ent = fts_read(fts) {
            if cancel?.isSet == true { break }
            let info = Int32(ent.pointee.fts_info)
            let path = String(cString: ent.pointee.fts_path)
            let rel = String(path.dropFirst(prefixLen))
            if info == FTS_F, let st = ent.pointee.fts_statp {
                out.append(Entry(rel: rel, kind: .file, size: Int64(st.pointee.st_size), link: nil))
            } else if info == FTS_SL || info == FTS_SLNONE {
                let target = (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) ?? ""
                out.append(Entry(rel: rel, kind: .symlink, size: 0, link: target))
            }
        }
        return out
    }

    static func analyze(_ src: URL) -> SourceInfo {
        var info = SourceInfo()
        info.size = DirScanner.size(of: src)
        for e in enumerate(src) {
            switch e.kind {
            case .file:
                info.files += 1; info.logicalBytes += e.size; info.largestFile = max(info.largestFile, e.size)
            case .symlink:
                info.symlinks += 1
            }
            let comps = e.rel.split(separator: "/")
            for c in comps.dropLast() where bundleExtensions.contains((String(c) as NSString).pathExtension) {
                let b = String(c)
                if !info.bundles.contains(b) && info.bundles.count < 10 { info.bundles.append(b) }
            }
        }
        if bundleExtensions.contains(src.pathExtension) && !info.bundles.contains(src.lastPathComponent) {
            info.bundles.insert(src.lastPathComponent, at: 0)
        }
        return info
    }

    static func chooseMethod(source: SourceInfo, target: VolumeInfo) -> Method {
        guard target.lacksUnixSemantics else { return .copy }
        if source.symlinks > 0 { return .tar(tr("%1$@ cannot store symbolic links (found %2$@)", target.fsType, source.symlinks)) }
        if !source.bundles.isEmpty { return .tar(tr("Bundles (%1$@) lose permissions and signatures on %2$@", source.bundles.prefix(3).joined(separator: ", "), target.fsType)) }
        return .copy
    }

    // MARK: Копирование

    static func copy(_ src: URL, to dst: URL, method: Method, target: VolumeInfo) -> (ok: Bool, message: String) {
        switch method {
        case .copy:
            var args = [String]()
            if target.lacksUnixSemantics { args += ["--norsrc", "--noextattr", "--noqtn", "--noacl"] }
            args += [src.path, dst.path]
            let r = Shell.run("/usr/bin/ditto", args, env: ["COPYFILE_DISABLE": "1"])
            return (r.ok, r.ok ? tr("copied") : r.err)
        case .tar:
            let r = Shell.run("/usr/bin/tar", ["-cf", dst.path, "-C", src.deletingLastPathComponent().path, src.lastPathComponent],
                              env: ["COPYFILE_DISABLE": "1"])
            return (r.ok, r.ok ? tr("archive created") : r.err)
        }
    }

    // MARK: Проверка

    static func sha256(of url: URL) -> String? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        var hasher = SHA256()
        while true {
            let chunk = h.readData(ofLength: 4 << 20)
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Проверка копии: те же файлы, те же размеры, при `checksums` — те же SHA-256.
    static func verifyCopy(src: URL, dst: URL, checksums: Bool, progress: ScanProgress) -> (ok: Bool, message: String) {
        let a = enumerate(src, cancel: progress.cancel)
        // dst называется так же, как src, но лежит в другой папке
        let b = enumerate(dst, cancel: progress.cancel).filter { !($0.rel as NSString).lastPathComponent.hasPrefix("._") }
        let dstName = dst.lastPathComponent, srcName = src.lastPathComponent
        var map: [String: Entry] = [:]
        for e in b { map[srcName + e.rel.dropFirst(dstName.count)] = e }
        for e in a {
            if progress.cancel.isSet { return (false, tr("canceled")) }
            guard let c = map[e.rel] else { return (false, tr("missing from copy: %@", e.rel)) }
            switch e.kind {
            case .file:
                guard c.kind == .file, c.size == e.size else { return (false, tr("size differs: %@", e.rel)) }
                if checksums {
                    let s1 = sha256(of: src.deletingLastPathComponent().appendingPathComponent(e.rel))
                    let s2 = sha256(of: dst.deletingLastPathComponent().appendingPathComponent(dstName + e.rel.dropFirst(srcName.count)))
                    guard s1 != nil, s1 == s2 else { return (false, tr("checksum differs: %@", e.rel)) }
                }
                progress.add(bytes: e.size, files: 1)
            case .symlink:
                guard c.kind == .symlink, c.link == e.link else { return (false, tr("symbolic link differs: %@", e.rel)) }
            }
        }
        return (true, tr("verified %1$@ entries%2$@", a.count, checksums ? tr(" with checksums") : ""))
    }

    /// Проверка tar: читаем архив сами (ustar/pax), сверяем пути, размеры и (опционально) SHA-256 содержимого.
    static func verifyTar(src: URL, tar: URL, checksums: Bool, progress: ScanProgress) -> (ok: Bool, message: String) {
        let expected = enumerate(src, cancel: progress.cancel)
        var want: [String: Entry] = [:]
        for e in expected { want[e.rel] = e }
        var seen = Set<String>()
        guard let reader = TarReader(url: tar) else { return (false, tr("could not open archive")) }
        while let h = reader.next(hashContents: checksums) {
            if progress.cancel.isSet { return (false, tr("canceled")) }
            var path = h.path
            while path.hasSuffix("/") { path.removeLast() }
            if path.hasPrefix("./") { path.removeFirst(2) }
            if (path as NSString).lastPathComponent.hasPrefix("._") { continue }
            guard let e = want[path] else { continue } // каталоги
            switch (e.kind, h.type) {
            case (.file, "0"), (.file, "\0"), (.file, "7"):
                guard h.size == e.size else { return (false, tr("size differs in archive: %@", path)) }
                if checksums {
                    let s = sha256(of: src.deletingLastPathComponent().appendingPathComponent(path))
                    guard s == h.sha256 else { return (false, tr("checksum differs in archive: %@", path)) }
                }
            case (.file, "1"):
                break // жёсткая ссылка — данные лежат в другой записи
            case (.symlink, "2"):
                guard h.linkName == e.link else { return (false, tr("symbolic link differs in archive: %@", path)) }
            default:
                return (false, tr("entry type differs in archive: %@", path))
            }
            seen.insert(path)
            progress.add(bytes: e.size, files: 1)
        }
        if reader.failed { return (false, tr("archive is corrupt")) }
        let missing = expected.count - seen.count
        if missing > 0 {
            let first = expected.first { !seen.contains($0.rel) }?.rel ?? ""
            return (false, tr("archive is missing %1$@ entries (for example, %2$@)", missing, first))
        }
        return (true, tr("verified %1$@ archive entries%2$@", expected.count, checksums ? tr(" with checksums") : ""))
    }
}

/// Минимальный читатель tar (ustar + pax-заголовки + GNU longname), достаточный для проверки архивов bsdtar.
final class TarReader {
    struct Header { var path: String; var size: Int64; var type: Character; var linkName: String; var sha256: String? }
    private let handle: FileHandle
    private(set) var failed = false

    init?(url: URL) {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        handle = h
    }
    deinit { try? handle.close() }

    private func read(_ n: Int) -> Data? {
        let d = handle.readData(ofLength: n)
        return d.count == n ? d : nil
    }

    private func field(_ d: Data, _ off: Int, _ len: Int) -> String {
        let slice = d.subdata(in: off..<off + len)
        let end = slice.firstIndex(of: 0) ?? slice.endIndex
        return String(decoding: slice[slice.startIndex..<end], as: UTF8.self)
    }

    private func number(_ d: Data, _ off: Int, _ len: Int) -> Int64 {
        let bytes = [UInt8](d.subdata(in: off..<off + len))
        if bytes[0] & 0x80 != 0 { // base-256
            var v: Int64 = Int64(bytes[0] & 0x7f)
            for b in bytes.dropFirst() { v = (v << 8) | Int64(b) }
            return v
        }
        let s = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: CharacterSet(charactersIn: " \0"))
        return Int64(s, radix: 8) ?? 0
    }

    /// Пропускает или хэширует содержимое записи и выравнивание до 512 байт.
    private func consume(_ size: Int64, hash: Bool) -> (Data?, String?) {
        var remaining = size
        var hasher = hash ? SHA256() : nil
        var collected: Data? = size <= 1 << 20 ? Data() : nil
        while remaining > 0 {
            let n = Int(min(remaining, 4 << 20))
            let d = handle.readData(ofLength: n)
            if d.count != n { failed = true; return (nil, nil) }
            hasher?.update(data: d)
            collected?.append(d)
            remaining -= Int64(n)
        }
        let pad = (512 - Int(size % 512)) % 512
        if pad > 0 { _ = handle.readData(ofLength: pad) }
        return (collected, hasher.map { $0.finalize().map { String(format: "%02x", $0) }.joined() })
    }

    func next(hashContents: Bool) -> Header? {
        var paxPath: String?, paxLink: String?, paxSize: Int64?, longName: String?, longLink: String?
        while true {
            guard let block = read(512) else { return nil }
            if block.allSatisfy({ $0 == 0 }) { return nil }
            let name = field(block, 0, 100)
            var size = number(block, 124, 12)
            let type = Character(UnicodeScalar(block[156]))
            let link = field(block, 157, 100)
            let magic = field(block, 257, 6)
            let prefix = magic.hasPrefix("ustar") ? field(block, 345, 155) : ""
            switch type {
            case "x", "g":
                let (data, _) = consume(size, hash: false)
                guard type == "x", let data else { continue }
                for rec in Self.paxRecords(data) {
                    switch rec.key {
                    case "path": paxPath = rec.value
                    case "linkpath": paxLink = rec.value
                    case "size": paxSize = Int64(rec.value)
                    default: break
                    }
                }
                continue
            case "L", "K":
                let (data, _) = consume(size, hash: false)
                let s = data.map { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
                if type == "L" { longName = s } else { longLink = s }
                continue
            default:
                if let paxSize { size = paxSize }
                let path = paxPath ?? longName ?? (prefix.isEmpty ? name : prefix + "/" + name)
                let isData = type == "0" || type == "\0" || type == "7"
                let (_, digest) = consume(isData ? size : 0, hash: hashContents && isData)
                if failed { return nil }
                return Header(path: path, size: isData ? size : 0, type: type, linkName: paxLink ?? longLink ?? link, sha256: digest)
            }
        }
    }

    static func paxRecords(_ data: Data) -> [(key: String, value: String)] {
        var out: [(String, String)] = []
        var i = data.startIndex
        while i < data.endIndex {
            guard let sp = data[i...].firstIndex(of: 0x20),
                  let len = Int(String(decoding: data[i..<sp], as: UTF8.self)), len > 0,
                  i + len <= data.endIndex else { break }
            let rec = data[(sp + 1)..<(i + len - 1)] // без завершающего \n
            if let eq = rec.firstIndex(of: 0x3d) {
                out.append((String(decoding: rec[rec.startIndex..<eq], as: UTF8.self),
                            String(decoding: rec[(eq + 1)...], as: UTF8.self)))
            }
            i += len
        }
        return out
    }
}
