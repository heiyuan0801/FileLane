import Foundation
import UniformTypeIdentifiers
import Darwin
import CArchive

public enum ArchiveFormat: String, CaseIterable, Sendable {
    case zip = "zip"
    case sevenZip = "7z"
    case tarGzip = "tar.gz"
    case tar = "tar"

    public var title: String { rawValue.uppercased() }
}

public enum ArchiveFailure: LocalizedError, Equatable {
    case invalid(String)
    case password
    case changed
    case unsafePath(String)
    case unsupported(String)
    case limit(String)

    public var errorDescription: String? {
        switch self {
        case .invalid(let details): return tr("无法处理压缩包。%@", details)
        case .password: return tr("该压缩包需要密码，或输入的密码不正确。")
        case .changed: return tr("压缩包已被修改，请重新打开后再试。")
        case .unsafePath(let path): return tr("压缩包中有不安全或冲突的路径，已停止操作。\n%@", path)
        case .unsupported(let details), .limit(let details): return details
        }
    }
}

public struct ArchiveProgress: Sendable {
    public let name: String
    public let completed: Int
    public let total: Int?
    public let bytes: Int64
}

public typealias ArchiveProgressHandler = @Sendable (ArchiveProgress) -> Void

/// Each instance is confined to a single synchronous background operation.
final class ArchiveMeter {
    let report: ArchiveProgressHandler?
    let total: Int?
    var bytes: Int64 = 0
    var completed = 0
    private var lastReport = 0.0
    init(_ report: ArchiveProgressHandler?, total: Int? = nil) {
        self.report = report
        self.total = total
    }

    func tick(_ name: String, force: Bool = false) throws {
        try Task.checkCancellation()
        guard let report else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if force || now - lastReport > 0.1 {
            report(ArchiveProgress(name: name, completed: completed, total: total, bytes: bytes))
            lastReport = now
        }
    }
}

public struct ArchiveMember: Sendable, Hashable, Identifiable {
    public enum Kind: Sendable { case file, folder, symbolicLink, unsupported }
    public let path: String
    public let name: String
    public let parent: String
    public let kind: Kind
    public let size: Int64?
    public let modified: Date?
    public let encrypted: Bool
    let link: String?
    let executable: Bool
    public var id: String { path }
    public var isDirectory: Bool { kind == .folder }
    public var isHidden: Bool {
        path == "__MACOSX" || path.hasPrefix("__MACOSX/") ||
            path.utf8.split(separator: 47).contains { $0.first == 46 }
    }

    init(_ path: String, kind: Kind, size: Int64? = nil, modified: Date? = nil,
         encrypted: Bool = false, link: String? = nil, executable: Bool = false) {
        self.path = path
        if let slash = path.unicodeScalars.lastIndex(of: "/") {
            name = String(path.unicodeScalars[path.unicodeScalars.index(after: slash)...])
            parent = String(path.unicodeScalars[..<slash])
        } else {
            name = path
            parent = ""
        }
        self.kind = kind
        self.size = size
        self.modified = modified
        self.encrypted = encrypted
        self.link = link
        self.executable = executable
    }

    /// A non-file identity. Virtual rows must never be handed to the file manager or pasteboard.
    public var url: URL {
        URL(string: "wenjian-archive:///")!.appendingPathComponent(path, isDirectory: isDirectory)
    }
}

public struct ArchiveIndex: Sendable {
    public let url: URL
    public let members: [ArchiveMember]
    public let totalBytes: Int64
    public let sizeKnown: Bool
    public let hiddenCount: Int
    public let encrypted: Bool
    let stamp: ArchiveStamp
    private let positions: [String: Int]
    private let children: [String: [Int]]

    init(url: URL, stamp: ArchiveStamp, members: [ArchiveMember], positions: [String: Int]) {
        self.url = url
        self.stamp = stamp
        self.members = members
        self.positions = positions
        self.totalBytes = members.reduce(Int64(0)) { partial, item in
            let sum = partial.addingReportingOverflow(item.size ?? 0)
            return sum.overflow ? Int64.max : sum.partialValue
        }
        sizeKnown = !members.contains { $0.kind == .file && $0.size == nil }
        hiddenCount = members.lazy.filter(\.isHidden).count
        encrypted = members.contains { $0.encrypted }
        children = Dictionary(grouping: members.indices, by: { members[$0].parent })
    }

    public func member(at path: String) -> ArchiveMember? {
        positions[path].map { members[$0] }
    }

    public func member(for id: URL) -> ArchiveMember? {
        guard id.scheme == "wenjian-archive" else { return nil }
        return member(at: String(decoding: id.path.utf8.dropFirst(), as: UTF8.self))
    }

    /// A non-empty search includes descendants of the current folder.
    public func list(in folder: String = "", query: String = "", sort: SortKey = .name,
                     ascending: Bool = true, showHidden: Bool = true, foldersFirst: Bool = true) throws -> [FileItem] {
        let filter = SearchFilter(query)
        let prefix = folder.isEmpty ? "" : folder + "/"
        var rows: [FileItem] = []
        func append(_ item: ArchiveMember) throws {
            try Task.checkCancellation()
            if !showHidden && item.isHidden { return }
            let url = item.url
            if !filter.isEmpty {
                guard filter.matchesName(item.name, url: url),
                      filter.matchesDetails(folder: item.isDirectory, size: item.size) else { return }
            }
            let ext = item.isDirectory ? "" : url.pathExtension.lowercased()
            let kind: FileKind
            switch item.kind {
            case .folder: kind = .folder
            case .symbolicLink: kind = .symbolicLink
            case .unsupported: kind = .special
            case .file: kind = item.encrypted ? .encrypted : .regular(ext)
            }
            rows.append(FileItem(url: url, name: item.name, isDirectory: item.isDirectory,
                                 isSymlink: item.kind == .symbolicLink, size: item.size,
                                 modified: item.modified, created: nil, accessed: nil,
                                 fileExtension: ext, fileKind: kind))
        }
        if filter.isEmpty {
            for i in children[folder] ?? [] { try append(members[i]) }
        } else {
            for member in members {
                try Task.checkCancellation()
                if prefix.isEmpty || member.path.hasPrefix(prefix) { try append(member) }
            }
        }
        try Catalog.sortItems(&rows, by: sort, ascending: ascending, foldersFirst: foldersFirst)
        return rows
    }
}

struct ArchiveStamp: Equatable, Sendable {
    let device: dev_t
    let inode: ino_t
    let bytes: Int64
    let modified: Int
    let nanoseconds: Int

    init(_ info: stat) {
        device = info.st_dev
        inode = info.st_ino
        bytes = info.st_size
        modified = info.st_mtimespec.tv_sec
        nanoseconds = info.st_mtimespec.tv_nsec
    }

    init(fd: Int32) throws {
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            throw ArchiveFailure.invalid(tr("请选择本地普通文件。"))
        }
        self.init(info)
    }
}

public enum Archives {
    static let maxCount = 250_000
    static let maxNames = 64 * 1024 * 1024
    static let blockSize = 128 * 1024
    static let rawExtensions: Set<String> = ["gz", "bz2", "xz"]
    private static let extensions = [
        "tar.gz", "tar.bz2", "tar.xz", "zip", "7z", "rar", "tar", "tgz", "tbz2", "tbz", "txz", "gz", "bz2", "xz"
    ]

    static func suffix(_ url: URL) -> String? {
        let name = url.lastPathComponent.lowercased()
        return extensions.first { name.hasSuffix("." + $0) }
    }

    public static func supports(_ url: URL) -> Bool { suffix(url) != nil }

    public static func folderName(for archive: URL) -> String {
        let name = archive.lastPathComponent
        let stem = suffix(archive).map { String(name.dropLast($0.count + 1)) } ?? name
        if stem.isEmpty || stem == ".." || stem == "." { return tr("解压文件") }
        return stem
    }

    static func withUTF8<T>(_ body: () throws -> T) rethrows -> T {
        let old = wj_begin_utf8()
        defer { wj_end_utf8(old) }
        return try body()
    }

    static func message(_ archive: OpaquePointer) -> ArchiveFailure {
        let reason = archive_error_string(archive).flatMap { String(validatingUTF8: $0) } ?? tr("格式不支持或文件已损坏。")
        let lower = reason.lowercased()
        if lower.contains("not supported") || lower.contains("unsupported") {
            return .unsupported(tr("此压缩方式或加密方式暂不支持。\n") + reason)
        }
        if lower.contains("passphrase") || lower.contains("password") { return .password }
        if lower.contains("crc") || lower.contains("checksum") { return .invalid(tr("文件校验失败，压缩包可能已损坏。")) }
        if lower.contains("unrecognized archive") { return .invalid(tr("无法识别格式，请检查扩展名和文件完整性。")) }
        if lower.contains("truncated") || lower.contains("unexpected end") { return .invalid(tr("压缩包数据不完整。")) }
        return .invalid(reason)
    }

    static func normalizedPath(_ raw: String) throws -> String {
        guard !raw.isEmpty, raw.utf8.count <= 4096, !raw.utf8.contains(0),
              raw.utf8.first != 47, raw.utf8.first != 92 else { throw ArchiveFailure.unsafePath(raw) }
        // Split on bytes, even when a separator shares a grapheme with a combining mark.
        let components = raw.utf8.split(whereSeparator: { $0 == 47 || $0 == 92 })
        var path: [String] = []
        for bytes in components {
            let component = String(decoding: bytes, as: UTF8.self)
            if component == "." { continue }
            guard component != "..", !component.utf8.contains(58),
                  component.utf8.count <= 1020, path.count < 128 else { throw ArchiveFailure.unsafePath(raw) }
            path.append(component)
        }
        return path.joined(separator: "/")
    }

    public static func index(_ url: URL, password: String? = nil,
                             progress: ArchiveProgressHandler? = nil) throws -> ArchiveIndex {
        try withUTF8 {
            let reader = try ArchiveReader(url, password: password)
            var members = [ArchiveMember]()
            var positions = [String: Int]()
            var explicit = Set<String>()
            var nameBytes = 0
            let meter = ArchiveMeter(progress)
            func record(_ item: ArchiveMember) throws {
                if let i = positions[item.path] {
                    guard members[i].isDirectory && item.isDirectory else {
                        throw ArchiveFailure.unsafePath(item.path)
                    }
                    members[i] = item
                } else {
                    nameBytes += item.path.utf8.count
                    guard members.count < maxCount, nameBytes <= maxNames else {
                        throw ArchiveFailure.limit(tr("压缩包内的项目过多或路径过长。"))
                    }
                    positions[item.path] = members.count
                    members.append(item)
                }
            }

            while let item = try reader.next() {
                try meter.tick(item.name)
                guard explicit.insert(item.path).inserted || item.isDirectory else {
                    throw ArchiveFailure.unsafePath(item.path)
                }
                var missing = [ArchiveMember]()
                var parent = item.parent
                while !parent.isEmpty {
                    if let pos = positions[parent] {
                        guard members[pos].isDirectory else { throw ArchiveFailure.unsafePath(parent) }
                        break
                    }
                    let folder = ArchiveMember(parent, kind: .folder)
                    missing.append(folder)
                    parent = folder.parent
                }
                for folder in missing.reversed() { try record(folder) }
                try record(item)
                meter.completed += 1
                try reader.skip()
            }
            try reader.verify()
            return ArchiveIndex(url: url, stamp: reader.stamp, members: members, positions: positions)
        }
    }
}

final class ArchiveReader {
    let url: URL
    let fd: Int32
    let archive: OpaquePointer
    let stamp: ArchiveStamp
    let raw: Bool
    private var count = 0
    private let emptyZip: Bool
    private let sequentialTar: Bool

    // The seekable ZIP reader requires a first central-directory entry. A
    // valid empty archive consists only of an EOCD and its optional comment.
    private static func isEmptyZip(_ fd: Int32, bytes: Int64) -> Bool {
        guard (22...65557).contains(bytes) else { return false }
        var end = [UInt8](repeating: 0, count: 22)
        guard pread(fd, &end, 22, 0) == 22,
              end.prefix(4).elementsEqual([0x50, 0x4b, 0x05, 0x06]),
              end[4..<20].allSatisfy({ $0 == 0 }) else { return false }
        return Int64(end[20]) + Int64(end[21]) * 256 + 22 == bytes
    }

    init(_ url: URL, password: String?, expected: ArchiveStamp? = nil) throws {
        try Task.checkCancellation()
        guard url.isFileURL, let suffix = Archives.suffix(url) else {
            throw ArchiveFailure.unsupported(tr("不支持该压缩包格式。"))
        }
        let fd = open(url.resolvingSymlinksInPath().path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw ArchiveFailure.invalid(tr("无法读取“%@”。", url.lastPathComponent)) }
        guard let archive = archive_read_new() else { close(fd); throw ArchiveFailure.invalid(tr("内存不足。")) }
        let raw = Archives.rawExtensions.contains(suffix)
        do {
            let stamp = try ArchiveStamp(fd: fd)
            if let expected, stamp != expected { throw ArchiveFailure.changed }
            func configure(_ status: Int32) throws {
                guard status == 0 else { throw Archives.message(archive) }
            }
            switch suffix {
            case "zip":
                try configure(archive_read_support_format_zip_seekable(archive))
                // Handle AppleDouble as data. Never apply its metadata during extraction.
                _ = archive_read_set_format_option(archive, "zip", "mac-ext", nil)
            case "7z": try configure(archive_read_support_format_7zip(archive))
            case "rar":
                try configure(archive_read_support_format_rar(archive))
                try configure(archive_read_support_format_rar5(archive))
            default:
                if suffix.hasSuffix("gz") { try configure(archive_read_support_filter_gzip(archive)) }
                if suffix.hasSuffix("bz2") || suffix == "tbz" { try configure(archive_read_support_filter_bzip2(archive)) }
                if suffix.hasSuffix("xz") || suffix == "txz" { try configure(archive_read_support_filter_xz(archive)) }
                try configure(raw ? archive_read_support_format_raw(archive) : archive_read_support_format_tar(archive))
            }
            if let password, !password.isEmpty {
                try configure(archive_read_add_passphrase(archive, password))
            }
            emptyZip = suffix == "zip" && Self.isEmptyZip(fd, bytes: stamp.bytes)
            if !emptyZip { try configure(archive_read_open_fd(archive, fd, Archives.blockSize)) }
            if raw && archive_filter_code(archive, 0) == 0 { throw ArchiveFailure.invalid(tr("压缩格式与扩展名不符。")) }
            self.url = url
            self.archive = archive
            self.fd = fd
            self.stamp = stamp
            self.raw = raw
            self.sequentialTar = !raw && !["zip", "7z", "rar", "tar"].contains(suffix)
        } catch {
            archive_read_free(archive)
            close(fd)
            throw error
        }
    }

    deinit {
        archive_read_free(archive)
        close(fd)
    }

    func verify() throws {
        guard try ArchiveStamp(fd: fd) == stamp else { throw ArchiveFailure.changed }
    }

    func skip() throws {
        // The single member in a raw stream has no next header to reach.
        if raw { return }
        if sequentialTar {
            // A compressed TAR may need to decode a whole large member before
            // the next header. Yield to cancellation between bounded blocks.
            var buffer: UnsafeRawPointer?
            var bytes = 0
            var offset: Int64 = 0
            while true {
                try Task.checkCancellation()
                let status = archive_read_data_block(archive, &buffer, &bytes, &offset)
                if status == 1 { return }
                guard status == 0 else { throw Archives.message(archive) }
            }
        }
        guard archive_read_data_skip(archive) >= 0 else { throw Archives.message(archive) }
    }

    private func filename(_ entry: OpaquePointer) throws -> String {
        if raw { return Archives.folderName(for: url) }
        if let bytes = archive_entry_pathname_utf8(entry), let utf8 = String(validatingUTF8: bytes) {
            return utf8
        }
        if let bytes = archive_entry_pathname(entry) {
            if let utf8 = String(validatingUTF8: bytes) { return utf8 }
            // ZIP without its Unicode flag can carry legacy code-page bytes.
            // Only use the fallback for unconvertible names, before path validation.
            let length = strnlen(bytes, 4097)
            if length <= 4096, url.pathExtension.lowercased() == "zip",
               let decoded = String(data: Data(bytes: bytes, count: length), encoding: TextDocument.gb18030) {
                return decoded
            }
        }
        throw ArchiveFailure.invalid(tr("无法识别压缩包内的文件名编码。"))
    }

    func next() throws -> ArchiveMember? {
        if emptyZip || (raw && count > 0) { return nil }
        while true {
            try Task.checkCancellation()
            var entry: OpaquePointer?
            let status = archive_read_next_header(archive, &entry)
            if status == 1 { return nil }
            guard status == 0, let entry else { throw Archives.message(archive) }
            count += 1
            guard count <= Archives.maxCount else { throw ArchiveFailure.limit(tr("压缩包项目超过 25 万。")) }
            let filename = try filename(entry)
            let path = try Archives.normalizedPath(filename)
            let type = archive_entry_filetype(entry)
            let kind: ArchiveMember.Kind
            if archive_entry_hardlink(entry) != nil { kind = .unsupported }
            else if type == S_IFDIR { kind = .folder }
            else if type == S_IFREG { kind = .file }
            else if type == S_IFLNK { kind = .symbolicLink }
            else { kind = .unsupported }
            if path.isEmpty && kind == .folder { try skip(); continue }
            guard !path.isEmpty else { throw ArchiveFailure.unsafePath(filename) }
            let link = (archive_entry_symlink_utf8(entry) ?? archive_entry_symlink(entry)).flatMap {
                String(validatingUTF8: $0)
            }
            let size = archive_entry_size_is_set(entry) != 0 ? archive_entry_size(entry) : nil
            if let size, size < 0 { throw ArchiveFailure.invalid(tr("文件大小无效。")) }
            let date = archive_entry_mtime_is_set(entry) != 0
                ? Date(timeIntervalSince1970: TimeInterval(archive_entry_mtime(entry))) : nil
            return ArchiveMember(path, kind: kind, size: kind == .file ? size : nil, modified: date,
                                 encrypted: archive_entry_is_encrypted(entry) != 0,
                                 link: link, executable: (archive_entry_perm(entry) & 0o111) != 0)
        }
    }
}
