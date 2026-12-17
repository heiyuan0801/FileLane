import Foundation
import Darwin
import CArchive

public enum ExtractionLayout: Sendable {
    case folder, contents
}

/// Retaining this object keeps the materialized preview files alive. They are
/// removed together as soon as the last preview consumer releases it.
public final class ArchivePreview: Sendable {
    private let storage: ArchiveStage
    public let urls: [URL]
    fileprivate init(stage: ArchiveStage, urls: [URL]) {
        storage = stage
        self.urls = urls
    }
}

extension Archives {
    public static func extract(_ index: ArchiveIndex, into directory: URL, layout: ExtractionLayout = .folder,
                               selecting paths: [String]? = nil, relativeTo folder: String = "",
                               password: String? = nil, progress: ArchiveProgressHandler? = nil) throws -> [URL] {
        let plan = try ExtractionPlan(index, selecting: paths, relativeTo: folder, layout: layout)
        let stage = try ArchiveStage(in: directory)
        defer { withExtendedLifetime(stage) {} }
        try plan.write(in: stage.root, password: password, preview: false, report: progress)
        try Task.checkCancellation()
        // The commit phase does not observe cancellation. Completed siblings are never replaced.
        switch layout {
        case .folder:
            let name = folderName(for: index.url)
            // ZIP of Folder/ normally already contains Folder/. Keep that layer
            // exactly once. Never change the base used by a link to resolve "..".
            let source: URL
            if paths == nil, folder.isEmpty, plan.roots.count == 1,
               let top = plan.roots.first, top.isDirectory, top.name == name, plan.links.isEmpty {
                source = stage.root.appendingPathComponent(top.name, isDirectory: true)
            } else {
                source = stage.root
            }
            let suffix = FileOperations.fileSuffix(directory.appendingPathComponent(name, isDirectory: true), folder: true)
            return [try ArchiveStage.publish(source, in: directory, name: name, folder: true, suffix: suffix)]
        case .contents:
            var results = [URL]()
            for entry in plan.roots {
                let source = stage.root.appendingPathComponent(entry.name, isDirectory: entry.isDirectory)
                do {
                    let suffix = FileOperations.fileSuffix(source, folder: entry.isDirectory)
                    results.append(try ArchiveStage.publish(source, in: directory, name: entry.name,
                                                            folder: entry.isDirectory, suffix: suffix))
                } catch {
                    guard !results.isEmpty else { throw error }
                    throw ArchiveFailure.invalid(tr("已解压的顶层项目 · %@\n%@", itemCount(results.count), error.localizedDescription))
                }
            }
            return results
        }
    }

    /// Read a bounded prefix for the text viewer without creating a decrypted
    /// file on disk. An intentionally truncated preview is not an integrity test.
    public static func readText(_ index: ArchiveIndex, path: String, password: String? = nil,
                                progress: ArchiveProgressHandler? = nil) throws -> TextDocument {
        guard let expected = index.member(at: path), expected.kind == .file else {
            throw ArchiveFailure.unsupported(tr("请选择普通文本文件。"))
        }
        if expected.encrypted && password?.isEmpty != false { throw ArchiveFailure.password }
        return try withUTF8 {
            let reader = try ArchiveReader(index.url, password: password, expected: index.stamp)
            let meter = ArchiveMeter(progress, total: 1)
            try meter.tick(expected.name)
            while let item = try reader.next() {
                guard item.path == path else { try reader.skip(); continue }
                guard expected == item else { throw ArchiveFailure.changed }
                let limit = TextDocument.previewLimit
                var data = Data()
                var buffer = [UInt8](repeating: 0, count: blockSize)
                while data.count <= limit {
                    try meter.tick(item.name)
                    let length = min(buffer.count, limit + 1 - data.count)
                    let n = archive_read_data(reader.archive, &buffer, length)
                    guard n >= 0 else { throw message(reader.archive) }
                    if n == 0 { break }
                    data.append(contentsOf: buffer.prefix(n))
                    meter.bytes += Int64(n)
                }
                try reader.verify()
                if let size = item.size, Int64(data.count) != min(size, Int64(limit + 1)) {
                    throw ArchiveFailure.invalid(tr("“%@”数据不完整。", item.name))
                }
                return try TextDocument.decode(data.prefix(limit), truncated: data.count > limit)
            }
            throw ArchiveFailure.changed
        }
    }

    public static func preview(_ index: ArchiveIndex, paths: [String], password: String? = nil,
                               progress: ArchiveProgressHandler? = nil) throws -> ArchivePreview {
        guard !paths.isEmpty, paths.allSatisfy({ index.member(at: $0)?.kind == .file }) else {
            throw ArchiveFailure.unsupported(tr("请选择压缩包中的普通文件进行预览。"))
        }
        let plan = try ExtractionPlan(index, selecting: paths, relativeTo: "", layout: .folder)
        let stage = try ArchiveStage(in: FileManager.default.temporaryDirectory)
        try plan.write(in: stage.root, password: password, preview: true, report: progress)
        return ArchivePreview(stage: stage, urls: paths.map { stage.root.appendingPathComponent($0, isDirectory: false) })
    }
}

private struct ExtractionPlan {
    let index: ArchiveIndex
    let entries: [ArchiveMember]
    let roots: [ArchiveMember]
    let relative: [String: String]
    let links: [(path: String, target: String)]

    init(_ index: ArchiveIndex, selecting paths: [String]?, relativeTo base: String, layout: ExtractionLayout) throws {
        try Task.checkCancellation()
        guard base.isEmpty || index.member(at: base)?.isDirectory == true else {
            throw ArchiveFailure.unsafePath(base)
        }
        let selected = paths.map(Set.init)
        if let selected {
            guard !selected.isEmpty else { throw ArchiveFailure.invalid(tr("请先选择项目。")) }
            for path in selected {
                guard index.member(at: path) != nil, base.isEmpty || path.hasPrefix(base + "/") else {
                    throw ArchiveFailure.unsafePath(path)
                }
            }
        }
        var required = Set<String>()
        if let selected {
            // Also include the implicit ancestors of search results.
            for path in selected {
                var cursor = path
                while cursor != base && !cursor.isEmpty && required.insert(cursor).inserted {
                    cursor = index.member(at: cursor)?.parent ?? ""
                }
            }
        }
        let depth = base.utf8.split(separator: 47).count
        var subtree = Set<String>()
        var entries = [ArchiveMember]()
        var roots = [ArchiveMember]()
        var relative = [String: String]()
        var kinds = [String: ArchiveMember.Kind]()
        for item in index.members {
            try Task.checkCancellation()
            guard base.isEmpty || item.path.hasPrefix(base + "/") else { continue }
            let includeTree = selected == nil || selected?.contains(item.path) == true || subtree.contains(item.parent)
            if includeTree && item.isDirectory { subtree.insert(item.path) }
            guard includeTree || required.contains(item.path) else { continue }
            if item.kind == .unsupported {
                throw ArchiveFailure.unsupported(tr("无法提取硬链接或特殊项目“%@”。可单独选择其他文件提取。", item.path))
            }
            let path = depth == 0 ? item.path :
                item.path.utf8.split(separator: 47).dropFirst(depth).map { String(decoding: $0, as: UTF8.self) }.joined(separator: "/")
            if item.parent == base { roots.append(item) }
            entries.append(item)
            relative[item.path] = path
            kinds[path] = item.kind
        }
        var links = [(path: String, target: String)]()
        for item in entries where item.kind == .symbolicLink {
            guard let path = relative[item.path], let target = item.link,
                  let resolved = Self.linkDestination(path, target: target, grouped: layout == .folder, kinds: kinds),
                  kinds[resolved] == .folder || kinds[resolved] == .file else {
                throw ArchiveFailure.unsupported(tr("链接“%@”没有指向本次提取范围内的普通文件或目录。请单独提取其他项目。", item.path))
            }
            links.append((path, target))
        }
        self.index = index
        self.entries = entries
        self.roots = roots
        self.relative = relative
        self.links = links
    }

    /// No absolute paths, escaping the output tree, or chains through other links.
    /// For extraction into an existing directory, sibling roots can be renamed
    /// independently so links must remain inside their own top-level directory.
    private static func linkDestination(_ path: String, target: String, grouped: Bool, kinds: [String: ArchiveMember.Kind]) -> String? {
        guard !target.isEmpty, target.utf8.first != 47, !target.utf8.contains(92),
              !target.utf8.contains(0), !target.utf8.contains(58) else { return nil }
        var components = path.utf8.split(separator: 47).dropLast().map { String(decoding: $0, as: UTF8.self) }
        if !grouped && components.isEmpty { return nil }
        for part in target.utf8.split(separator: 47) {
            if !components.isEmpty && kinds[components.joined(separator: "/")] != .folder { return nil }
            let segment = String(decoding: part, as: UTF8.self)
            if segment == "." { continue }
            if segment == ".." {
                guard components.count > (grouped ? 0 : 1) else { return nil }
                components.removeLast()
            } else { components.append(segment) }
        }
        return components.joined(separator: "/")
    }

    func write(in root: URL, password: String?, preview: Bool, report: ArchiveProgressHandler?) throws {
        try Archives.withUTF8 {
            let reader = try ArchiveReader(index.url, password: password, expected: index.stamp)
            let writer = try ExtractionWriter(root: root, preview: preview, source: reader.fd)
            let meter = ArchiveMeter(report, total: entries.count)
            var pending = Set<String>()
            var estimated: Int64 = 0
            for item in entries {
                try meter.tick(item.name)
                if item.encrypted && password?.isEmpty != false { throw ArchiveFailure.password }
                guard let path = relative[item.path] else { throw ArchiveFailure.unsafePath(item.path) }
                if item.isDirectory {
                    try writer.createDirectory(path)
                    meter.completed += 1
                } else if item.kind == .file {
                    let size = item.size ?? 0
                    try writer.checkBudget(used: estimated, next: size)
                    estimated += size
                    pending.insert(item.path)
                }
            }
            while !pending.isEmpty, let header = try reader.next() {
                guard pending.remove(header.path) != nil else { try reader.skip(); continue }
                guard let path = relative[header.path], header.kind == .file,
                      header == index.member(at: header.path) else { throw ArchiveFailure.changed }
                try writer.writeFile(path, header: header, from: reader, meter: meter)
                meter.completed += 1
            }
            guard pending.isEmpty else { throw ArchiveFailure.changed }
            try reader.verify()
            // Do not create a symlink until all writes have completed.
            for link in links {
                try meter.tick(link.path)
                try writer.createLink(link.path, target: link.target)
                meter.completed += 1
            }
            if !preview {
                for entry in entries.reversed() where entry.isDirectory {
                    try Task.checkCancellation()
                    if let path = relative[entry.path], let date = entry.modified {
                        try writer.restoreDate(path, modified: date)
                    }
                }
            }
            try meter.tick(tr("准备完成"), force: true)
        }
    }
}

private final class ExtractionWriter {
    let root: URL
    let preview: Bool
    let budget: Int64
    let rootFD: Int32
    private let quarantine: Data?
    private let buffer: UnsafeMutableRawPointer

    init(root: URL, preview: Bool, source: Int32) throws {
        self.root = root
        self.preview = preview
        let limit: Int64 = (preview ? 4 : 128) * 1024 * 1024 * 1024
        let available = try? root.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity
        budget = min(limit, available.map { max(0, Int64($0) - 64 * 1024 * 1024) } ?? limit)
        let fd = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw Archives.systemError(root) }
        rootFD = fd
        quarantine = Self.quarantineAttribute(from: source)
        buffer = UnsafeMutableRawPointer.allocate(byteCount: Archives.blockSize, alignment: 16)
    }

    deinit { close(rootFD); buffer.deallocate() }

    private static func quarantineAttribute(from source: Int32) -> Data? {
        let key = "com.apple.quarantine"
        let size = fgetxattr(source, key, nil, 0, 0, 0)
        guard size > 0, size <= 65536 else { return nil }
        var data = Data(count: size)
        let count = data.withUnsafeMutableBytes { fgetxattr(source, key, $0.baseAddress, size, 0, 0) }
        return count == size ? data : nil
    }

    func checkBudget(used: Int64, next: Int64) throws {
        guard next >= 0, next <= budget - used else {
            let amount = fileBytes(budget)
            throw ArchiveFailure.limit(preview ? tr("预览需要的临时空间超过 %@，请先提取文件。", amount)
                                       : tr("本次解压超过可用额度 %@，请释放磁盘空间或分批提取。", amount))
        }
    }

    /// Traverse only directories that this extraction created. Never follow a symlink.
    private func inParent<T>(_ path: String, _ body: (Int32, String) throws -> T) throws -> T {
        var parts = path.utf8.split(separator: 47)
        guard let leaf = parts.popLast() else { throw ArchiveFailure.unsafePath(path) }
        var dir = rootFD
        defer { if dir != rootFD { close(dir) } }
        for part in parts {
            let name = String(decoding: part, as: UTF8.self)
            let nested = openat(dir, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard nested >= 0 else { throw ArchiveFailure.unsafePath(path) }
            if dir != rootFD { close(dir) }
            dir = nested
        }
        return try body(dir, String(decoding: leaf, as: UTF8.self))
    }

    func createDirectory(_ path: String) throws {
        try inParent(path) { parent, name in
            guard mkdirat(parent, name, 0o700) == 0 else {
                throw Archives.systemError(root.appendingPathComponent(name, isDirectory: true))
            }
        }
    }

    func restoreDate(_ path: String, modified: Date) throws {
        guard let seconds = Int(exactly: modified.timeIntervalSince1970) else { return }
        try inParent(path) { parent, name in
            let time = timespec(tv_sec: seconds, tv_nsec: 0)
            _ = utimensat(parent, name, [time, time], AT_SYMLINK_NOFOLLOW)
        }
    }

    func createLink(_ path: String, target: String) throws {
        try inParent(path) { parent, name in
            guard symlinkat(target, parent, name) == 0 else {
                throw Archives.systemError(root.appendingPathComponent(name, isDirectory: false))
            }
        }
    }

    func writeFile(_ path: String, header: ArchiveMember, from reader: ArchiveReader, meter: ArchiveMeter) throws {
        try inParent(path) { parent, name in
            let url = root.appendingPathComponent(path, isDirectory: false)
            let mode: mode_t = !preview && header.executable ? 0o700 : 0o600
            let fd = openat(parent, name, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, mode)
            guard fd >= 0 else { throw Archives.systemError(url) }
            var openFile = true
            defer { if openFile { close(fd) } }
            var size: Int64 = 0
            while true {
                try meter.tick(name)
                let n = archive_read_data(reader.archive, buffer, Archives.blockSize)
                if n == 0 { break }
                guard n > 0 else { throw Archives.message(reader.archive) }
                try checkBudget(used: meter.bytes, next: Int64(n))
                if let expected = header.size, size + Int64(n) > expected {
                    throw ArchiveFailure.invalid(tr("“%@”数据长度超出预期。", name))
                }
                var offset = 0
                while offset < n {
                    let count = Darwin.write(fd, buffer.advanced(by: offset), n - offset)
                    if count < 0 && errno == EINTR { continue }
                    guard count > 0 else { throw Archives.systemError(url) }
                    offset += count
                }
                size += Int64(n)
                meter.bytes += Int64(n)
            }
            if let expected = header.size, size != expected {
                throw ArchiveFailure.invalid(tr("“%@”数据不完整。", name))
            }
            if let quarantine {
                let result = quarantine.withUnsafeBytes {
                    fsetxattr(fd, "com.apple.quarantine", $0.baseAddress, $0.count, 0, 0)
                }
                if result != 0 { throw Archives.systemError(url) }
            }
            if let modified = header.modified, let seconds = Int(exactly: modified.timeIntervalSince1970) {
                let time = timeval(tv_sec: seconds, tv_usec: 0)
                _ = futimes(fd, [time, time])
            }
            openFile = false
            guard close(fd) == 0 else { throw Archives.systemError(url) }
        }
    }
}
