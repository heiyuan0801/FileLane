import Darwin
import Foundation
import UniformTypeIdentifiers

/// Synchronous operations for a background worker. All destinations are exclusive.
public enum FileOperations {
    public static func createFolder(in directory: URL, name: String) throws -> URL {
        let url = try child(name, of: directory, folder: true)
        guard mkdir(url.path, 0o777) == 0 else { throw failure(errno, url) }
        return url
    }

    public static func createFile(in directory: URL, name: String) throws -> URL {
        let url = try child(name, of: directory, folder: false)
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL, 0o666)
        guard fd >= 0 else { throw failure(errno, url) }
        guard close(fd) == 0 else { throw failure(errno, url) }
        return url
    }

    public static func rename(_ source: URL, to name: String) throws -> URL {
        try batchRename([source], to: [name])[0]
    }

    /// Uses the order shown in the preview. The caller can also supply its own names to batchRename.
    public static func numberedNames(_ sources: [URL], prefix: String, start: Int = 1) -> [String] {
        sources.enumerated().map { index, source in
            let (number, overflow) = max(start, 0).addingReportingOverflow(index)
            let suffix = fileSuffix(source, folder: source.hasDirectoryPath)
            return prefix + String(format: "%03lld", overflow ? Int.max : number) + suffix
        }
    }

    public static func batchRename(_ sources: [URL], to names: [String]) throws -> [URL] {
        guard sources.count == names.count else { throw Problem(tr("文件与新名称数量不一致。")) }
        let items = try selection(sources)
        let original = Set(items.map(\.key))
        var reserved = Set<Key>()
        var targets = [URL]()
        for (index, item) in items.enumerated() {
            let target = try child(names[index], of: item.parent.url, folder: item.folder != nil)
            let key = item.parent.key(names[index])
            guard reserved.insert(key).inserted else { throw conflict(target) }
            if try !original.contains(key) && exists(target) {
                throw conflict(target)
            }
            targets.append(target)
        }

        // Temporarily vacate names needed by another item or a case-only change.
        var stage = [Int: URL]()
        for (i, item) in items.enumerated()
            where reserved.contains(item.key) && item.url.lastPathComponent != names[i] {
            stage[i] = item.parent.url.appendingPathComponent(
                ".wenjian-\(UUID().uuidString)", isDirectory: item.folder != nil)
        }

        var steps = [(from: URL, to: URL)]()
        do {
            for (i, temp) in stage {
                try moveExclusive(sources[i], temp)
                steps.append((sources[i], temp))
            }
            for i in sources.indices where sources[i].lastPathComponent != names[i] {
                let from = stage[i] ?? sources[i]
                try moveExclusive(from, targets[i])
                steps.append((from, targets[i]))
            }
        } catch {
            // Reverse the exact moves, including both stages of swaps. Never overwrite on rollback.
            var remaining = [String]()
            for step in steps.reversed() {
                do { try moveExclusive(step.to, step.from) }
                catch { remaining.append(step.to.path) }
            }
            guard remaining.isEmpty else {
                throw Problem(tr("%@\n无法完全还原，请检查以下位置：\n%@", error.localizedDescription, remaining.joined(separator: "\n")))
            }
            throw error
        }
        return targets
    }

    static func validateCompression(_ sources: [URL], to directory: URL) throws {
        let items = try selection(sources)
        _ = try Directory(directory)
        try rejectDescendants(of: items, containing: [directory])
    }

    /// Copies get a numeric suffix on conflict. Moves fail preflight on conflict.
    public static func transfer(_ sources: [URL], to directory: URL, move: Bool) throws -> [URL] {
        let items = try selection(sources)
        let destination = try Directory(directory)
        try rejectDescendants(of: items, containing: [directory])
        var reserved = Set<Key>()
        var targets = [URL]()
        for item in items {
            let source = item.url
            let folder = item.folder != nil
            if move && destination.id == item.parent.id {
                targets.append(source)
                continue
            }
            let suffix = fileSuffix(source, folder: folder)
            let stem = source.lastPathComponent.dropLast(suffix.count)
            var name = source.lastPathComponent
            var index = 2
            while true {
                let target = try child(name, of: directory, folder: folder)
                if try !reserved.contains(destination.key(name)) && !exists(target) {
                    reserved.insert(destination.key(name))
                    targets.append(target)
                    break
                }
                guard !move else { throw conflict(target) }
                name = "\(stem) \(index)\(suffix)"
                index += 1
            }
        }

        return try perform(items, operation: move ? tr("移动") : tr("复制")) { i, item in
            let target = targets[i]
            if move {
                if destination.id != item.parent.id { try moveExclusive(item.url, target) }
            } else {
                try FileManager.default.copyItem(at: item.url, to: target)
            }
            return target
        }
    }

    public static func trash(_ sources: [URL]) throws -> [URL] {
        try perform(selection(sources), operation: tr("移到废纸篓")) { _, item in
            var result: NSURL?
            try FileManager.default.trashItem(at: item.url, resultingItemURL: &result)
            guard let url = result as URL? else {
                throw Problem(tr("已移到废纸篓，但系统未返回新位置。"))
            }
            return url
        }
    }

    private static func perform(_ items: [Item], operation: String,
                                _ action: (Int, Item) throws -> URL) throws -> [URL] {
        var results = [URL]()
        for (i, item) in items.enumerated() {
            do { results.append(try action(i, item)) }
            catch {
                let progress = items.count > 1 ? tr("已完成 %@/%@ 项。\n", i, items.count) : ""
                throw Problem(tr("%@“%@”%@失败。\n%@", progress, item.url.lastPathComponent, operation, error.localizedDescription))
            }
        }
        return results
    }

    static func moveExclusive(_ from: URL, _ to: URL) throws {
        guard renamex_np(from.path, to.path, UInt32(RENAME_EXCL)) != 0 else { return }
        let code = errno
        if code == EXDEV || code == ENOTSUP {
            // Foundation supports cross-volume moves and refuses existing destinations.
            try FileManager.default.moveItem(at: from, to: to)
        } else {
            throw failure(code, to)
        }
    }

    static func child(_ name: String, of directory: URL, folder: Bool) throws -> URL {
        try checkPath(directory)
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              isComponent(name) else {
            throw Problem(tr("请输入有效名称，不能使用斜杠、空字符、单独的“.”或“..”。"))
        }
        return directory.appendingPathComponent(name, isDirectory: folder)
    }

    private static func checkPath(_ url: URL) throws {
        let parts = url.pathComponents
        guard url.isFileURL, parts.first == "/", parts.dropFirst().allSatisfy(isComponent) else {
            throw Problem(tr("无效的文件路径。"))
        }
    }

    private static func isComponent(_ name: String) -> Bool {
        // A slash plus a combining mark is a single Swift Character but still a path separator.
        name != "." && name != ".." && !name.utf8.contains(47) && !name.utf8.contains(0)
    }

    static func fileSuffix(_ source: URL, folder: Bool) -> String {
        let ext = source.pathExtension
        guard !ext.isEmpty else { return "" }
        if folder && !UTType.types(tag: ext, tagClass: .filenameExtension, conformingTo: .package)
            .contains(where: \.isDeclared) { return "" }
        return "." + ext
    }

    // A dangling link still occupies a name. Always inspect the leaf without following it.
    static func exists(_ url: URL) throws -> Bool {
        var info = stat()
        if lstat(url.path, &info) == 0 { return true }
        let code = errno
        if code == ENOENT { return false }
        throw failure(code, url)
    }

    private struct Identity: Hashable {
        let device: dev_t
        let inode: ino_t
        init(_ info: stat) { device = info.st_dev; inode = info.st_ino }
    }

    private struct Key: Hashable {
        let directory: Identity
        let name: String
    }

    private struct Directory {
        let url: URL
        let id: Identity
        let caseSensitive: Bool

        init(_ url: URL) throws {
            try checkPath(url)
            var info = stat()
            guard stat(url.path, &info) == 0 else { throw failure(errno, url) }
            guard info.st_mode & S_IFMT == S_IFDIR else { throw Problem(tr("请选择有效的目标文件夹。")) }
            self.url = url
            id = Identity(info)
            caseSensitive = (try? url.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
                .volumeSupportsCaseSensitiveNames) ?? false
        }

        func key(_ name: String) -> Key {
            Key(directory: id, name: caseSensitive ? name : name.lowercased())
        }
    }

    private struct Item {
        let url: URL
        let parent: Directory
        let folder: Identity?
        var key: Key { parent.key(url.lastPathComponent) }
    }

    private static func selection(_ sources: [URL]) throws -> [Item] {
        var parents = [URL: Directory]()
        var seen = Set<Key>()
        var items = [Item]()
        for source in sources {
            try checkPath(source)
            guard source.pathComponents.count > 1 else { throw Problem(tr("不能操作根目录。")) }
            let url = source.deletingLastPathComponent()
            let parent = try parents[url] ?? Directory(url)
            parents[url] = parent
            var info = stat()
            guard lstat(source.path, &info) == 0 else { throw failure(errno, source) }
            let folder = info.st_mode & S_IFMT == S_IFDIR ? Identity(info) : nil
            let item = Item(url: source, parent: parent, folder: folder)
            guard seen.insert(item.key).inserted else { throw Problem(tr("请勿重复选择同一项。")) }
            items.append(item)
        }
        try rejectDescendants(of: items, containing: Array(parents.keys))
        return items
    }

    // Compare physical directories so symlinks and differently cased paths cannot hide recursion.
    private static func rejectDescendants(of items: [Item], containing locations: [URL]) throws {
        let folders = Set(items.compactMap(\.folder))
        guard !folders.isEmpty else { return }
        var checked = Set<Identity>()
        for location in locations {
            var cursor = location.resolvingSymlinksInPath()
            while true {
                var info = stat()
                guard stat(cursor.path, &info) == 0 else { throw failure(errno, cursor) }
                let id = Identity(info)
                guard !folders.contains(id) else {
                    throw Problem(tr("不能同时操作父目录和子项，也不能把文件夹传送到自身或其子目录。"))
                }
                guard cursor.path != "/", checked.insert(id).inserted else { break }
                cursor.deleteLastPathComponent()
            }
        }
    }

    private struct Problem: LocalizedError {
        let errorDescription: String?
        init(_ description: String) { errorDescription = description }
    }

    private static func conflict(_ url: URL) -> Problem {
        Problem(tr("“%@”已存在或名称重复，请更换名称。", url.lastPathComponent))
    }

    private static func failure(_ code: Int32, _ url: URL) -> Problem {
        switch code {
        case EEXIST, ENOTEMPTY: return conflict(url)
        case ENOENT: return Problem(tr("找不到“%@”或其所在目录。", url.lastPathComponent))
        case EACCES, EPERM, EROFS: return Problem(tr("没有权限修改“%@”或磁盘只读。", url.lastPathComponent))
        case ENAMETOOLONG: return Problem(tr("名称或路径过长。"))
        case ENOSPC: return Problem(tr("磁盘空间不足。"))
        default: return Problem(tr("无法处理“%@”（%@）。", url.lastPathComponent, String(cString: strerror(code))))
        }
    }
}
