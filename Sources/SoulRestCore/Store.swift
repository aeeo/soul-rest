import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// 共享状态文件：GUI、CLI 与 MCP 适配程序读写同一份 state.json。
/// 写入走「进程间 flock + 临时文件 + rename」；损坏文件改名保留后从默认值继续。
public struct StateStore: Sendable {
    public let directory: URL

    private static let stateFileName = "state.json"
    private static let lockFileName = "state.lock"

    public init(directory: URL? = nil) throws {
        let dir: URL
        if let directory {
            dir = directory
        } else {
            dir = try Self.resolveDirectory()
        }
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            throw SoulRestError.message("创建数据目录 \(dir.path) 失败：\(error.localizedDescription)")
        }
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        self.directory = dir
    }

    public static func resolveDirectory() throws -> URL {
        if let value = ProcessInfo.processInfo.environment["SOUL_REST_HOME"],
           !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return URL(fileURLWithPath: value, isDirectory: true)
        }
        guard let base = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first else {
            throw SoulRestError.message("找不到 Application Support；设置 SOUL_REST_HOME 后重试")
        }
        return base.appendingPathComponent(ServiceInfo.appID, isDirectory: true)
    }

    public var stateURL: URL {
        directory.appendingPathComponent(Self.stateFileName)
    }

    private var lockURL: URL {
        directory.appendingPathComponent(Self.lockFileName)
    }

    /// 只读。文件缺失时返回默认值；损坏时改名保留并回退到默认值。
    public func read() throws -> StateFile {
        try withLocked(write: false) { state in state }
    }

    /// 读-改-写在同一把锁内完成。闭包抛出错误时不写文件。
    public func update<T>(_ body: (inout StateFile) throws -> T) throws -> T {
        try withLocked(write: true, body)
    }

    private func withLocked<T>(
        write: Bool,
        _ body: (inout StateFile) throws -> T
    ) throws -> T {
        let fd = open(lockURL.path, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else {
            throw SoulRestError.message("打开锁文件 \(lockURL.path) 失败：\(errorText())")
        }
        defer {
            _ = flock(fd, LOCK_UN)
            _ = close(fd)
        }
        guard flock(fd, LOCK_EX) == 0 else {
            throw SoulRestError.message("锁住 \(lockURL.path) 失败：\(errorText())")
        }

        var state = try readLocked()
        let result = try body(&state)
        if write {
            state.version = ServiceInfo.stateVersion
            state.revision = state.revision &+ 1
            try writeLocked(state)
        }
        return result
    }

    private func readLocked() throws -> StateFile {
        guard FileManager.default.fileExists(atPath: stateURL.path) else {
            return StateFile()
        }
        let data: Data
        do {
            data = try Data(contentsOf: stateURL)
        } catch {
            throw SoulRestError.message("读取 \(stateURL.path) 失败：\(error.localizedDescription)")
        }
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let dictionary = object as? [String: Any] else {
            return try backupCorrupt(reason: "不是合法 JSON 对象")
        }
        let version = (dictionary["version"] as? NSNumber)?.int64Value ?? 0
        if version > Int64(ServiceInfo.stateVersion) {
            throw SoulRestError.message(
                "状态文件 \(stateURL.path) 版本 \(version)，本版本只认识 \(ServiceInfo.stateVersion)；未覆盖"
            )
        }
        guard version == Int64(ServiceInfo.stateVersion) else {
            return try backupCorrupt(
                reason: "版本 \(version) 缺失或不是 \(ServiceInfo.stateVersion)"
            )
        }
        do {
            var state = try JSONDecoder().decode(StateFile.self, from: data)
            state.sanitize()
            return state
        } catch {
            return try backupCorrupt(reason: error.localizedDescription)
        }
    }

    private func backupCorrupt(reason: String) throws -> StateFile {
        let backup = corruptBackupURL()
        do {
            try FileManager.default.moveItem(at: stateURL, to: backup)
        } catch {
            throw SoulRestError.message(
                "状态文件 \(stateURL.path) 损坏（\(reason)），改名到 \(backup.path) 也失败：\(error.localizedDescription)"
            )
        }
        FileHandle.standardError.write(
            Data("[soul-rest] 状态文件损坏（\(reason)），已保留为 \(backup.path)，从默认状态继续\n".utf8)
        )
        return StateFile()
    }

    private func corruptBackupURL() -> URL {
        let stamp = nowMs()
        var candidate = directory.appendingPathComponent("state.corrupt-\(stamp).json")
        var suffix = 1
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent("state.corrupt-\(stamp)-\(suffix).json")
            suffix += 1
        }
        return candidate
    }

    private func writeLocked(_ state: StateFile) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data: Data
        do {
            data = try encoder.encode(state)
        } catch {
            throw SoulRestError.message("序列化状态失败：\(error.localizedDescription)")
        }
        let tmp = directory.appendingPathComponent("state.json.tmp-\(getpid())")
        var payload = data
        payload.append(0x0A)
        do {
            try payload.write(to: tmp)
        } catch {
            throw SoulRestError.message("写入 \(tmp.path) 失败：\(error.localizedDescription)")
        }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tmp.path)
        if rename(tmp.path, stateURL.path) != 0 {
            let reason = errorText()
            try? FileManager.default.removeItem(at: tmp)
            throw SoulRestError.message("替换 \(stateURL.path) 失败：\(reason)")
        }
    }

    private func errorText() -> String {
        String(cString: strerror(errno))
    }
}
