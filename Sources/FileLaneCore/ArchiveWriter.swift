import Foundation
import CArchive
import Darwin

/// A private, same-volume staging area. Only completed output is published.
final class ArchiveStage: Sendable {
    let root: URL
    private let identity: ArchiveStamp

    init(in directory: URL) throws {
        guard directory.isFileURL else { throw ArchiveFailure.unsafePath(directory.path) }
        root = directory.appendingPathComponent(".wenjian-\(UUID().uuidString)", isDirectory: true)
        guard mkdir(root.path, 0o700) == 0 else { throw Archives.systemError(directory) }
        var info = stat()
        guard lstat(root.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else {
            throw ArchiveFailure.changed
        }
        identity = ArchiveStamp(info)
    }

    deinit {
        // The whole stage can have been moved to its final destination.
        // Do not remove a different item subsequently created at this URL.
        var info = stat()
        if lstat(root.path, &info) == 0, identity.inode == info.st_ino, identity.device == info.st_dev {
            try? FileManager.default.removeItem(at: root)
        }
    }

    static func publish(_ source: URL, in directory: URL, name: String, folder: Bool, suffix: String = "") throws -> URL {
        let stem = String(name.dropLast(suffix.count))
        for i in 1...100_000 {
            let label = i == 1 ? name : "\(stem) \(i)\(suffix)"
            let target = try FileOperations.child(label, of: directory, folder: folder)
            if try FileOperations.exists(target) { continue }
            try FileOperations.moveExclusive(source, target)
            return target
        }
        throw ArchiveFailure.invalid(tr("同名项目过多，请更换输出位置。"))
    }
}

extension Archives {
    static func systemError(_ url: URL, code: Int32 = errno) -> Error {
        let reason: String
        switch code {
        case EEXIST: return ArchiveFailure.unsafePath(url.lastPathComponent)
        case ENOSPC: reason = tr("磁盘空间不足")
        case EACCES, EPERM, EROFS: reason = tr("没有权限或磁盘只读")
        case ENAMETOOLONG: reason = tr("名称或路径过长")
        case ENOENT: reason = tr("找不到文件或文件夹")
        default: reason = String(cString: strerror(code))
        }
        return ArchiveFailure.invalid("“\(url.lastPathComponent)”\(reason)。")
    }

    public static func suggestedName(for urls: [URL], format: ArchiveFormat = .zip) -> String {
        let base = urls.count == 1 ? urls[0].lastPathComponent : tr("归档")
        return base + "." + format.rawValue
    }

    @discardableResult
    public static func compress(_ sources: [URL], format: ArchiveFormat = .zip,
                                in destination: URL? = nil, name: String? = nil,
                                progress: ArchiveProgressHandler? = nil) throws -> URL {
        try Task.checkCancellation()
        guard let first = sources.first else { throw ArchiveFailure.invalid(tr("请先选择要压缩的项目。")) }
        let directory = destination ?? first.deletingLastPathComponent()
        try FileOperations.validateCompression(sources, to: directory)
        let suffix = "." + format.rawValue
        var filename = name ?? suggestedName(for: sources, format: format)
        if !filename.lowercased().hasSuffix(suffix) { filename += suffix }
        _ = try FileOperations.child(filename, of: directory, folder: false)
        let stage = try ArchiveStage(in: directory)
        defer { withExtendedLifetime(stage) {} }
        let temporary = stage.root.appendingPathComponent("output", isDirectory: false)
        try withUTF8 {
            let writer = try ArchiveWriter(output: temporary, format: format, progress: progress)
            for source in sources { try writer.addTree(source) }
            try writer.finish()
        }
        try Task.checkCancellation()
        return try ArchiveStage.publish(temporary, in: directory, name: filename, folder: false, suffix: suffix)
    }
}

private final class ArchiveWriter {
    private let handle: OpaquePointer
    private let fd: Int32
    private let meter: ArchiveMeter
    private var names = Set<String>()
    private var nameBytes = 0
    private var completed = false
    private let buffer: UnsafeMutableRawPointer

    init(output: URL, format: ArchiveFormat, progress: ArchiveProgressHandler?) throws {
        let fd = open(output.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Archives.systemError(output) }
        guard let handle = archive_write_new() else { close(fd); throw ArchiveFailure.invalid(tr("内存不足。")) }
        self.fd = fd
        self.handle = handle
        buffer = UnsafeMutableRawPointer.allocate(byteCount: Archives.blockSize, alignment: 16)
        meter = ArchiveMeter(progress)
        switch format {
        case .zip: try check(archive_write_set_format_zip(handle))
        case .sevenZip: try check(archive_write_set_format_7zip(handle))
        case .tarGzip, .tar:
            try check(archive_write_set_format_pax_restricted(handle))
            if format == .tarGzip { try check(archive_write_add_filter_gzip(handle)) }
        }
        try check(archive_write_open_fd(handle, fd))
    }

    deinit {
        if !completed { archive_write_fail(handle) }
        archive_write_free(handle)
        close(fd)
        buffer.deallocate()
    }

    private func check(_ result: Int32) throws {
        guard result == 0 else { throw Archives.message(handle) }
    }

    func addTree(_ root: URL) throws {
        let top = root.lastPathComponent
        let type = try add(root, as: top)
        guard type == S_IFDIR else { return }
        var failure: Error?
        guard let tree = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: [], options: [.producesRelativePathURLs],
            errorHandler: { _, error in failure = error; return false }
        ) else { throw ArchiveFailure.invalid(tr("无法读取“%@”。", top)) }
        while let url = tree.nextObject() as? URL {
            try autoreleasepool {
                let type = try add(url, as: top + "/" + url.relativePath)
                if type == S_IFLNK { tree.skipDescendants() }
            }
        }
        if let failure { throw failure }
    }

    private func add(_ source: URL, as path: String) throws -> mode_t {
        try meter.tick(path)
        nameBytes += path.utf8.count
        guard nameBytes <= Archives.maxNames, names.count < Archives.maxCount else {
            throw ArchiveFailure.limit(tr("项目过多，请分批压缩。"))
        }
        guard !path.utf8.contains(92), try Archives.normalizedPath(path) == path,
              names.insert(path).inserted else { throw ArchiveFailure.unsafePath(path) }
        var info = stat()
        guard lstat(source.path, &info) == 0 else { throw Archives.systemError(source) }
        let type = info.st_mode & S_IFMT
        guard type == S_IFREG || type == S_IFDIR || type == S_IFLNK else {
            throw ArchiveFailure.unsupported(tr("无法压缩特殊文件“%@”。", path))
        }
        guard let entry = archive_entry_new() else { throw ArchiveFailure.invalid(tr("内存不足。")) }
        defer { archive_entry_free(entry) }
        archive_entry_set_pathname_utf8(entry, type == S_IFDIR ? path + "/" : path)
        archive_entry_set_mode(entry, info.st_mode & (S_IFMT | 0o777))
        archive_entry_set_size(entry, type == S_IFREG ? info.st_size : 0)
        archive_entry_set_mtime(entry, info.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec)
        if type == S_IFLNK {
            let contents = try FileManager.default.destinationOfSymbolicLink(atPath: source.path)
            // Store the link itself. Never follow it into a file outside the selection.
            archive_entry_set_symlink_utf8(entry, contents)
        }
        try check(archive_write_header(handle, entry))
        if type == S_IFREG {
            try addContents(source, stamp: ArchiveStamp(info), name: path)
        }
        try check(archive_write_finish_entry(handle))
        meter.completed += 1
        return type
    }

    private func addContents(_ file: URL, stamp: ArchiveStamp, name: String) throws {
        let input = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard input >= 0 else { throw Archives.systemError(file) }
        defer { close(input) }
        let changed = ArchiveFailure.invalid(tr("“%@”在压缩期间发生变化，请重试。", name))
        guard try ArchiveStamp(fd: input) == stamp else { throw changed }
        var remaining = stamp.bytes
        while remaining > 0 {
            try meter.tick(name)
            let count = read(input, buffer, min(Archives.blockSize, Int(remaining)))
            if count < 0 && errno == EINTR { continue }
            guard count >= 0 else { throw Archives.systemError(file) }
            guard count > 0 else { throw changed }
            var offset = 0
            while offset < count {
                let written = archive_write_data(handle, buffer.advanced(by: offset), count - offset)
                guard written > 0 else { throw Archives.message(handle) }
                offset += written
            }
            remaining -= Int64(count)
            meter.bytes += Int64(count)
        }
        guard try ArchiveStamp(fd: input) == stamp else { throw changed }
    }

    func finish() throws {
        try meter.tick(tr("正在完成压缩"), force: true)
        try check(archive_write_close(handle))
        completed = true
    }
}
