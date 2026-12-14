import Foundation
import AppKit

// MARK: - Форматирование

enum Fmt {
    static func bytes(_ b: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, b), countStyle: .file)
    }

    static let date: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.dateStyle = .medium
        f.timeStyle = .none
        return f
    }()
}

let homePath: String = URL(fileURLWithPath: NSHomeDirectory()).standardizedFileURL.path
let homeURL = URL(fileURLWithPath: homePath, isDirectory: true)

func home(_ rel: String) -> URL { homeURL.appendingPathComponent(rel) }

extension URL {
    /// Путь с ~ вместо домашней папки — для показа пользователю.
    var tildePath: String {
        let p = path
        if p == homePath { return "~" }
        if p.hasPrefix(homePath + "/") { return "~" + p.dropFirst(homePath.count) }
        return p
    }

    var exists: Bool { FileManager.default.fileExists(atPath: path) }

    var isDirectory: Bool {
        var d: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &d) && d.boolValue
    }

    var isSymlink: Bool {
        (try? resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) ?? false
    }

    var modificationDate: Date? {
        (try? resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
    }

    /// Дочерние элементы (включая скрытые). Пустой массив при ошибке доступа.
    func children() -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: self, includingPropertiesForKeys: nil, options: [])) ?? []
    }
}

// MARK: - Запуск внешних команд

struct ShellResult {
    let status: Int32
    let out: String
    let err: String
    var ok: Bool { status == 0 }
}

enum Shell {
    static let searchPath = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"

    /// Запуск утилиты по имени (ищется в PATH, включая Homebrew — приложение из Finder получает урезанный PATH).
    @discardableResult
    static func tool(_ name: String, _ args: [String], cwd: URL? = nil, env: [String: String] = [:], timeout: TimeInterval? = nil) -> ShellResult {
        run("/usr/bin/env", [name] + args, cwd: cwd, env: env, timeout: timeout)
    }

    @discardableResult
    static func run(_ exe: String, _ args: [String], cwd: URL? = nil, env: [String: String] = [:], timeout: TimeInterval? = nil) -> ShellResult {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        if let cwd { p.currentDirectoryURL = cwd }
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = searchPath
        for (k, v) in env { environment[k] = v }
        p.environment = environment
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch {
            return ShellResult(status: -1, out: "", err: error.localizedDescription)
        }
        var timedOut = false
        if let timeout {
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                if p.isRunning { timedOut = true; p.terminate() }
            }
        }
        // stderr читаем в отдельном потоке, а не в GCD: иначе при вызове из concurrentPerform пул потоков
        // может исчерпаться, и ожидание зависнет навсегда.
        var errData = Data()
        let done = DispatchSemaphore(value: 0)
        let reader = Thread {
            errData = err.fileHandleForReading.readDataToEndOfFile()
            done.signal()
        }
        reader.start()
        let outData = out.fileHandleForReading.readDataToEndOfFile()
        done.wait()
        p.waitUntilExit()
        return ShellResult(status: timedOut ? -2 : p.terminationStatus,
                           out: String(decoding: outData, as: UTF8.self),
                           err: timedOut ? tr("no response after %@ s", Int(timeout ?? 0)) : String(decoding: errData, as: UTF8.self))
    }

    static func exists(_ name: String) -> Bool {
        run("/usr/bin/which", [name]).ok
    }
}

// MARK: - Потокобезопасные счётчики для прогресса

final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
    func set() { lock.lock(); value = true; lock.unlock() }
}

final class ScanProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var _bytes: Int64 = 0
    private var _files: Int = 0
    private var _current: String = ""
    let cancel = Flag()

    func add(bytes: Int64, files: Int) {
        lock.lock(); _bytes += bytes; _files += files; lock.unlock()
    }
    func setCurrent(_ s: String) { lock.lock(); _current = s; lock.unlock() }
    var snapshot: (bytes: Int64, files: Int, current: String) {
        lock.lock(); defer { lock.unlock() }
        return (_bytes, _files, _current)
    }
}

// MARK: - Журнал действий

enum ActionLog {
    static let url: URL = {
        let dir = home("Library/Logs/DiskCleaner")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("actions.log")
    }()

    static func write(_ line: String) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        let data = Data("[\(stamp)] \(line)\n".utf8)
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile(); h.write(data); try? h.close()
        } else {
            try? data.write(to: url)
        }
    }
}

// MARK: - Запущенные приложения

enum RunningApps {
    static func isRunning(bundleID: String) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
    }

    static func isProcessRunning(_ name: String) -> Bool {
        Shell.run("/usr/bin/pgrep", ["-x", name]).ok
    }

    static var runningBundleIDs: Set<String> {
        Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleIdentifier })
    }
}
