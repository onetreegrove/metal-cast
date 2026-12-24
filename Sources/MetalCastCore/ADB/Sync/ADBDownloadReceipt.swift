import Darwin
import Foundation

/// One locked receipt per active download, beside the upload ledger. Recovery never scans user folders.
final class ADBDownloadReceipt {
    private struct Record: Codable {
        let path: String
        let device: dev_t
        let inode: ino_t

        func matches(_ status: stat) -> Bool {
            status.st_mode & S_IFMT == S_IFREG && status.st_dev == device && status.st_ino == inode
        }

        // A replacement at the same path is no longer ours. Never follow links or remove directories.
        func removePart() -> Bool {
            var current = stat()
            guard lstat(path, &current) == 0 else { return errno == ENOENT }
            guard matches(current) else { return true }
            return unlink(path) == 0 || errno == ENOENT
        }
    }

    private let record: Record
    private let receiptURL: URL
    private let lock: FileHandle

    init(part: URL, fd: Int32, ledgerURL: URL) throws {
        var status = stat()
        guard fstat(fd, &status) == 0 else {
            throw ADBFileError.protocolError(stage: "RECV", detail: "无法核对本地临时文件")
        }
        record = Record(path: part.path, device: status.st_dev, inode: status.st_ino)
        receiptURL = Self.url(for: part, ledgerURL: ledgerURL)
        try FileManager.default.createDirectory(at: ledgerURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let handle = open(receiptURL.path, O_WRONLY | O_CREAT | O_EXCL | O_EXLOCK | O_NONBLOCK | O_CLOEXEC, 0o600)
        guard handle >= 0 else {
            throw ADBFileError.protocolError(stage: "RECV", detail: "无法创建下载恢复记录")
        }
        lock = FileHandle(fileDescriptor: handle, closeOnDealloc: true)
        do {
            try lock.write(contentsOf: JSONEncoder().encode(record))
        } catch {
            unlink(receiptURL.path)
            throw error
        }
    }

    func verify(byteCount: UInt64) throws {
        var status = stat()
        guard lstat(record.path, &status) == 0, record.matches(status),
              status.st_size >= 0, UInt64(status.st_size) == byteCount else {
            throw ADBFileError.targetChanged("下载临时文件已被替换或长度异常，未发布文件")
        }
    }

    func cleanup() -> Bool {
        withExtendedLifetime(lock) {
            guard record.removePart() else { return false }
            return unlink(receiptURL.path) == 0 || errno == ENOENT
        }
    }

    private static func url(for part: URL, ledgerURL: URL) -> URL {
        ledgerURL.appendingPathExtension("download" + part.lastPathComponent + ".json")
    }

    static func recover(ledgerURL: URL) {
        let folder = ledgerURL.deletingLastPathComponent()
        let prefix = ledgerURL.lastPathComponent + ".download.MetalCast-"
        let suffix = ".part.json"
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return }
        for name in files where name.hasPrefix(prefix) && name.hasSuffix(suffix) {
            let token = String(name.dropFirst(prefix.count).dropLast(suffix.count))
            guard UUID(uuidString: token) != nil else { continue }
            let receipt = folder.appendingPathComponent(name)
            let fd = open(receipt.path, O_RDONLY | O_NOFOLLOW | O_EXLOCK | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { continue } // Still owned by a running download, or unavailable.
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? handle.close() }
            var status = stat()
            guard fstat(fd, &status) == 0, status.st_mode & S_IFMT == S_IFREG, status.st_size <= 16_384,
                  let data = try? handle.readToEnd(), let record = try? JSONDecoder().decode(Record.self, from: data),
                  record.path.hasPrefix("/"), Self.url(for: URL(fileURLWithPath: record.path), ledgerURL: ledgerURL) == receipt,
                  record.removePart() else { continue }
            unlink(receipt.path)
        }
    }
}
