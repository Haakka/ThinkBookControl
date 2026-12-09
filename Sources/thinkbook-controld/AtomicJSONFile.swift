import Darwin
import Foundation
import ThinkBookShared

func posixError(_ code: Int32 = errno) -> POSIXError {
    POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
}

enum AtomicJSONFile {
    static func load<T: Decodable>(_ type: T.Type, from path: String) throws -> T? {
        guard let data = try IPCWire.readDaemonFile(at: path) else { return nil }
        return try IPCWire.decoder().decode(type, from: data)
    }

    static func loadWithRecovery<T: Decodable>(
        _ type: T.Type, from path: String, defaultValue: T
    ) -> (value: T, warning: String?) {
        let url = URL(fileURLWithPath: path)
        let name = url.lastPathComponent
        var problem: String
        do {
            if let value = try load(type, from: path) { return (value, nil) }
            problem = "缺少 \(name)"
        } catch {
            let epoch = Int(Date().timeIntervalSince1970)
            var quarantine = path + ".corrupt.\(epoch)"
            if FileManager.default.fileExists(atPath: quarantine) { quarantine += "." + UUID().uuidString }
            problem = rename(path, quarantine) == 0 ? "已隔离损坏的 \(name)" : "无法读取或隔离 \(name)"
            if let backup = try? load(type, from: path + ".bak") {
                return (backup, problem + "，已从备份恢复")
            }
            return (defaultValue, problem + "，已使用安全默认值")
        }
        do {
            if let backup = try load(type, from: path + ".bak") {
                return (backup, problem + "，已从备份恢复")
            }
        } catch {
            return (defaultValue, problem + "且备份不可读取，已使用安全默认值")
        }
        // A previous run may have quarantined the primary without being able to save its replacement.
        let siblings = try? FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path)
        if siblings?.contains(where: { $0.hasPrefix(name + ".corrupt.") }) == true {
            return (defaultValue, problem + "，已使用安全默认值")
        }
        return (defaultValue, nil)
    }

    static func save<T: Codable>(_ value: T, to path: String) throws {
        let data = try IPCWire.encoder().encode(value)
        if let previous = try? IPCWire.readDaemonFile(at: path),
           (try? IPCWire.decoder().decode(T.self, from: previous)) != nil {
            try? write(previous, to: path + ".bak", mode: 0o600, durable: true)
        }
        try write(data, to: path, mode: 0o600, durable: true)
    }

    static func write(_ data: Data, to path: String, mode: mode_t, durable: Bool = false) throws {
        var template = Array((path + ".XXXXXX").utf8CString)
        let descriptor = mkstemp(&template)
        guard descriptor >= 0 else { throw posixError() }
        let temporary = String(cString: template)
        var committed = false
        defer {
            close(descriptor)
            if !committed { unlink(temporary) }
        }
        guard fcntl(descriptor, F_SETFD, FD_CLOEXEC) == 0 else { throw posixError() }
        try data.withUnsafeBytes { content in
            guard let base = content.baseAddress else { return }
            var offset = 0
            while offset < content.count {
                let count = Darwin.write(descriptor, base.advanced(by: offset), content.count - offset)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw posixError() }
                offset += count
            }
        }
        guard fchmod(descriptor, mode) == 0 else { throw posixError() }
        if durable {
            guard fcntl(descriptor, F_FULLFSYNC) == 0 || fsync(descriptor) == 0 else { throw posixError() }
        }
        let parent = URL(fileURLWithPath: path).deletingLastPathComponent().path
        let directory = durable ? open(parent, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) : -1
        defer { if directory >= 0 { close(directory) } }
        if durable && directory < 0 { throw posixError() }
        guard rename(temporary, path) == 0 else { throw posixError() }
        committed = true
        if durable && fsync(directory) != 0 { throw posixError() }
    }
}

func prepareConfigDirectory() throws {
    try FileManager.default.createDirectory(
        atPath: DaemonConfig.directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755]
    )
    try verifyConfigDirectory(allowMissing: false)
}

func verifyConfigDirectory(allowMissing: Bool) throws {
    var info = stat()
    let result = lstat(DaemonConfig.directory, &info)
    if allowMissing && result != 0 && errno == ENOENT { return }
    guard result == 0, info.st_mode & S_IFMT == S_IFDIR,
          info.st_uid == 0, info.st_mode & 0o022 == 0 else {
        throw IPCError.unavailable("ThinkBookThermal configuration directory must be owned and writable only by root")
    }
}
