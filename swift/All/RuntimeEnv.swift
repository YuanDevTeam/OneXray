import Foundation
import Darwin

/// Retires starts synchronously, while Core work and Stop wait on a background queue.
final class XrayRuntimeLifecycle: @unchecked Sendable {
    private let stateLock = NSLock()
    private let coreQueue = DispatchQueue(label: "net.yuandev.onexray.core.lifecycle", qos: .userInitiated)
    private var generation: UInt64 = 0

    func beginStart() -> UInt64 {
        stateLock.lock()
        defer { stateLock.unlock() }
        generation &+= 1
        return generation
    }

    func isCurrent(_ token: UInt64) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return token == generation
    }

    func check(_ token: UInt64) throws {
        guard isCurrent(token) else { throw CancellationError() }
    }

    func start(
        generation token: UInt64,
        operation: @escaping @Sendable () throws -> Void,
        completion: @escaping @Sendable (Error?) -> Void
    ) {
        coreQueue.async {
            do {
                try self.check(token)
                try operation()
                try self.check(token)
                completion(nil)
            } catch {
                completion(error)
            }
        }
    }

    @discardableResult
    func stop(
        operation: @escaping @Sendable () -> Void,
        completion: @escaping @Sendable (UInt64) -> Void
    ) -> UInt64 {
        stateLock.lock()
        defer { stateLock.unlock() }
        generation &+= 1
        let token = generation
        // Enqueue before admitting a newer generation, so this Stop cannot close it.
        coreQueue.async {
            operation()
            completion(token)
        }
        return token
    }
}

enum XrayRuntimeLogError: LocalizedError {
    case invalidDirectory(String)
    case invalidFile(String)

    var errorDescription: String? {
        switch self {
        case let .invalidDirectory(path): return "Invalid runtime log directory: \(path)"
        case let .invalidFile(path): return "Invalid runtime log file: \(path)"
        }
    }
}

/// Clear only the two managed logs after the previous Core has stopped.
func clearXrayRuntimeLogs(in directory: URL, fileManager: FileManager = .default) throws {
    guard let directoryType = try xrayRuntimeLogFileType(directory) else { return }
    guard directoryType == S_IFDIR else {
        throw XrayRuntimeLogError.invalidDirectory(directory.path)
    }
    var files: [URL] = []
    for name in ["access.log", "error.log"] {
        let file = directory.appendingPathComponent(name)
        guard let type = try xrayRuntimeLogFileType(file) else { continue }
        guard type == S_IFREG else { throw XrayRuntimeLogError.invalidFile(file.path) }
        files.append(file)
    }
    // Validate both before removing either; do not follow links or enumerate run/.
    for file in files { try fileManager.removeItem(at: file) }
}

private func xrayRuntimeLogFileType(_ url: URL) throws -> mode_t? {
    var info = stat()
    if lstat(url.path, &info) == 0 { return info.st_mode & S_IFMT }
    if errno == ENOENT { return nil }
    throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSFilePathErrorKey: url.path])
}

/// Materializes an Error as a concrete Foundation NSError whose
/// NSLocalizedDescriptionKey survives NetworkExtension XPC (NSSecureCoding),
/// where Swift's in-process LocalizedError bridging is unavailable.
func tunnelTransportError(_ error: Error) -> NSError {
    let nsError = error as NSError
    var userInfo: [String: Any] = [:]
    if let description = nsError.userInfo[NSLocalizedDescriptionKey] as? String {
        let trimmed = description.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            userInfo[NSLocalizedDescriptionKey] = trimmed
        }
    }
    if userInfo[NSLocalizedDescriptionKey] == nil {
        let trimmed = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            userInfo[NSLocalizedDescriptionKey] = trimmed
        }
    }
    return NSError(domain: nsError.domain, code: nsError.code, userInfo: userInfo)
}

/// Returns whether the compiled Xray config enables writing an error log file.
func xrayErrorLogEnabled(in xrayJson: String?) -> Bool {
    guard let xrayJson, !xrayJson.isEmpty,
          let root = try? JSONSerialization.jsonObject(with: Data(xrayJson.utf8)) as? [String: Any],
          let log = root["log"] as? [String: Any],
          let errorPath = log["error"] as? String else {
        return false
    }
    let trimmed = errorPath.trimmingCharacters(in: .whitespacesAndNewlines)
    return !trimmed.isEmpty && trimmed != "none"
}

private let xrayStartupErrorMaxMessageBytes = 4096
private let xrayStartupErrorMaxLogBytes: Int64 = 65536

/// Appends a Core startup failure to managed `error.log` when error logging is enabled.
/// Never follows symbolic links, never creates a log file when logging is disabled,
/// bounds individual messages, and stops appending once `error.log` reaches the cap.
func recordXrayStartupError(
    _ message: String,
    in directory: URL,
    xrayJson: String?
) throws {
    guard xrayErrorLogEnabled(in: xrayJson) else { return }
    let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    let bounded = truncateUtf8(trimmed, maxBytes: xrayStartupErrorMaxMessageBytes)
    guard let directoryType = try xrayRuntimeLogFileType(directory) else { return }
    guard directoryType == S_IFDIR else {
        throw XrayRuntimeLogError.invalidDirectory(directory.path)
    }
    let file = directory.appendingPathComponent("error.log")
    if let type = try xrayRuntimeLogFileType(file), type != S_IFREG {
        throw XrayRuntimeLogError.invalidFile(file.path)
    }
    let fd = open(file.path, O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
    guard fd >= 0 else {
        let code = errno
        if code == ELOOP || code == EISDIR {
            throw XrayRuntimeLogError.invalidFile(file.path)
        }
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSFilePathErrorKey: file.path])
    }
    defer { Darwin.close(fd) }
    var info = stat()
    guard fstat(fd, &info) == 0 else {
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSFilePathErrorKey: file.path])
    }
    guard (info.st_mode & S_IFMT) == S_IFREG else {
        throw XrayRuntimeLogError.invalidFile(file.path)
    }
    let line = "\(xrayStartupErrorTimestamp()) [Error] Failed to start Xray: \(bounded)\n"
    let data = Data(line.utf8)
    guard info.st_size >= 0,
          Int64(info.st_size) + Int64(data.count) <= xrayStartupErrorMaxLogBytes else {
        return
    }
    try data.withUnsafeBytes { rawBuffer in
        guard let base = rawBuffer.baseAddress else { return }
        var offset = 0
        while offset < rawBuffer.count {
            let written = Darwin.write(fd, base.advanced(by: offset), rawBuffer.count - offset)
            if written < 0 {
                if errno == EINTR { continue }
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSFilePathErrorKey: file.path])
            }
            offset += written
        }
    }
}

private func truncateUtf8(_ text: String, maxBytes: Int) -> String {
    guard text.utf8.count > maxBytes else { return text }
    let suffix = "..."
    let budget = max(0, maxBytes - suffix.utf8.count)
    var result = ""
    var bytes = 0
    for scalar in text.unicodeScalars {
        let scalarBytes = scalar.utf8.count
        if bytes + scalarBytes > budget { break }
        result.unicodeScalars.append(scalar)
        bytes += scalarBytes
    }
    return result + suffix
}

private func xrayStartupErrorTimestamp() -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy/MM/dd HH:mm:ss"
    return formatter.string(from: Date())
}

/// Preserve Core-owned environment entries while installing the platform FD.
/// Resource paths for the System Extension are applied by its caller afterwards.
func xrayRuntimeEnvWithTunFd(_ object: Any?, fd: Int32) throws -> [String: Any] {
    var env: [String: Any]
    if let object, !(object is NSNull) {
        guard let existing = object as? [String: Any] else {
            throw CocoaError(.propertyListReadCorrupt)
        }
        env = existing
    } else {
        env = [:]
    }
    env["xray.tun.fd"] = "\(fd)"
    return env
}
