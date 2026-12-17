import Foundation

public struct FileItem: Identifiable, Hashable, Sendable {
    public let url: URL
    public let name: String
    public let isDirectory: Bool
    public let isSymlink: Bool
    public let size: Int64?
    public let modified: Date?
    public let created: Date?
    public let accessed: Date?
    public let fileExtension: String
    let fileKind: FileKind
    public var kind: String { fileKind.title }
    public func date(for key: SortKey) -> Date? {
        switch key {
        case .modified: return modified
        case .created: return created
        case .accessed: return accessed
        default: return nil
        }
    }
    public var id: URL { url }
}

public enum SortKey: String, CaseIterable, Codable, Sendable {
    case name, modified, created, accessed, size, kind, fileExtension

    public var isDate: Bool { self == .modified || self == .created || self == .accessed }
    public var defaultAscending: Bool { !isDate && self != .size }
    public var availableInArchive: Bool { self != .created && self != .accessed }
}

public enum Difference: String, Sendable {
    case onlyHere, different, same
}

public enum Catalog {
    private static let keys: Set<URLResourceKey> = [
        .isDirectoryKey, .isPackageKey, .isSymbolicLinkKey, .fileSizeKey,
        .contentModificationDateKey, .creationDateKey, .contentAccessDateKey
    ]

    /// Call on a background task. An inaccessible root is an error, while an unreadable
    /// subtree (or a file removed during enumeration) does not discard the other results.
    public static func list(_ directory: URL, showHidden: Bool, query: String, recursive: Bool,
                            sort: SortKey, ascending: Bool, foldersFirst: Bool = true) throws -> [FileItem] {
        try Task.checkCancellation()
        guard directory.isFileURL else { throw CocoaError(.fileReadUnsupportedScheme) }
        let filter = SearchFilter(query)
        var options: FileManager.DirectoryEnumerationOptions = [.skipsPackageDescendants, .producesRelativePathURLs]
        if !recursive || filter.isEmpty { options.insert(.skipsSubdirectoryDescendants) }
        if !showHidden { options.insert(.skipsHiddenFiles) }

        // DirectoryEnumerator does not follow a link, even when it was explicitly opened.
        let isLink = try directory.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true
        let root = isLink ? directory.resolvingSymlinksInPath() : directory
        var rootFailure: Error?
        guard let entries = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: Array(keys), options: options,
            errorHandler: { url, error in
                if url.path == root.path {
                    rootFailure = error
                    return false
                }
                return !Task.isCancelled
            }
        ) else { throw CocoaError(.fileReadUnknown, userInfo: [NSURLErrorKey: root]) }

        var items: [FileItem] = []
        while let url = entries.nextObject() as? URL {
            try Task.checkCancellation()
            autoreleasepool {
                if let item = fileItem(at: url, relativeTo: directory, filter: filter) {
                    items.append(item)
                }
            }
        }
        try Task.checkCancellation()
        if let rootFailure { throw rootFailure }
        try sortItems(&items, by: sort, ascending: ascending, foldersFirst: foldersFirst)
        return items
    }

    static func fileItem(at url: URL, relativeTo directory: URL? = nil, filter: SearchFilter) -> FileItem? {
        let name = url.lastPathComponent
        guard filter.matchesName(name, url: url),
              let values = try? url.resourceValues(forKeys: keys) else { return nil }
        let link = values.isSymbolicLink == true
        let target = link
            ? try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
            : values
        let folder = target?.isDirectory == true && target?.isPackage != true
        let size = folder ? nil : values.fileSize.map(Int64.init)
        guard filter.matchesDetails(folder: folder, size: size) else { return nil }
        let ext = folder ? "" : url.pathExtension.lowercased()
        let kind: FileKind
        if link { kind = .symbolicLink }
        else if folder { kind = .folder }
        else if values.isPackage == true { kind = ext == "app" ? .application : .package }
        else { kind = .regular(ext) }
        // Preserve the path in the address bar when browsing a symlink or /tmp.
        // DirectoryEnumerator returns the physical path even for a logical root.
        let location = directory?.appendingPathComponent(url.relativePath, isDirectory: url.hasDirectoryPath)
            ?? URL(fileURLWithPath: url.path, isDirectory: values.isDirectory == true)
        return FileItem(url: location, name: name, isDirectory: folder, isSymlink: link,
                        size: size, modified: values.contentModificationDate, created: values.creationDate,
                        accessed: values.contentAccessDate, fileExtension: ext, fileKind: kind)
    }

    /// Missing dates and sizes follow known values in both directions. Ties always
    /// use natural name order, then the path for repeated names in search results.
    public static func sortItems(_ items: inout [FileItem], by sort: SortKey, ascending: Bool,
                                 foldersFirst: Bool = true) throws {
        func precedes<T: Comparable>(_ left: T?, _ right: T?) -> Bool? {
            guard let left, let right else {
                return (left == nil) == (right == nil) ? nil : left != nil
            }
            if left == right { return nil }
            return ascending ? left < right : left > right
        }
        func ordered(_ result: ComparisonResult) -> Bool? {
            if result == .orderedSame { return nil }
            return result == (ascending ? .orderedAscending : .orderedDescending)
        }
        try Task.checkCancellation()
        var labels: [FileKind: String] = [:]
        if sort == .kind {
            for item in items where labels[item.fileKind] == nil {
                try Task.checkCancellation()
                labels[item.fileKind] = item.kind
            }
        }
        try items.sort { lhs, rhs in
            try Task.checkCancellation()
            if foldersFirst && lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
            let first: Bool?
            switch sort {
            case .name: first = nil
            case .modified, .created, .accessed: first = precedes(lhs.date(for: sort), rhs.date(for: sort))
            case .size: first = precedes(lhs.size, rhs.size)
            case .kind:
                let left = labels[lhs.fileKind] ?? "", right = labels[rhs.fileKind] ?? ""
                first = ordered(left.localizedStandardCompare(right))
            case .fileExtension: first = ordered(lhs.fileExtension.localizedStandardCompare(rhs.fileExtension))
            }
            if let first { return first }
            let names = lhs.name.localizedStandardCompare(rhs.name)
            if names == .orderedSame { return lhs.url.path < rhs.url.path }
            return sort != .name || ascending ? names == .orderedAscending : names == .orderedDescending
        }
    }

    /// A one-level, case-sensitive metadata comparison. A matching folder name does
    /// not imply equal contents, and file bytes are never read.
    public static func compare(_ items: [FileItem], with others: [FileItem]) -> [URL: Difference] {
        let peers = Dictionary(grouping: others, by: \.name)
        var result = [URL: Difference]()
        for item in items {
            guard let matches = peers[item.name] else {
                result[item.url] = .onlyHere
                continue
            }
            let peer = matches[0]
            let same = matches.count == 1 && item.isDirectory == peer.isDirectory
                && item.isSymlink == peer.isSymlink && item.fileKind == peer.fileKind
                && (item.isDirectory || (item.size == peer.size && item.modified == peer.modified))
            result[item.url] = same ? .same : .different
        }
        return result
    }
}

struct SearchFilter: Sendable {
    private(set) var terms: [String] = []
    private(set) var extensions = Set<String>()
    private(set) var directories: Bool?
    private(set) var sizes: [SizeRule] = []

    var isEmpty: Bool { terms.isEmpty && extensions.isEmpty && directories == nil && sizes.isEmpty }

    init(_ query: String) {
        for part in query.split(whereSeparator: \.isWhitespace) {
            let token = part.lowercased()
            if token.hasPrefix("ext:"), token.count > 4 {
                extensions.formUnion(token.dropFirst(4).split(separator: ",").map {
                    String($0.drop(while: { $0 == "." }))
                })
            } else if token.hasPrefix("size:"), let test = SizeRule(token.dropFirst(5)) {
                sizes.append(test)
            } else if ["type:folder", "type:文件夹", "type:資料夾", "type:フォルダ"].contains(token) {
                directories = true
            } else if ["type:file", "type:文件", "type:檔案", "type:ファイル"].contains(token) {
                directories = false
            } else {
                terms.append(String(part))
            }
        }
    }

    func matchesName(_ name: String, url: URL) -> Bool {
        (extensions.isEmpty || extensions.contains(url.pathExtension.lowercased()))
            && terms.allSatisfy { name.localizedStandardContains($0) }
    }

    func matchesDetails(folder: Bool, size: Int64?) -> Bool {
        if let directories, directories != folder { return false }
        if sizes.isEmpty { return true }
        guard let size else { return false }
        return sizes.allSatisfy { $0.matches(size) }
    }

}

struct SizeRule: Sendable {
    let op: String
    let bytes: Double

    init?(_ token: Substring) {
        let op = token.prefix { "<>=".contains($0) }
        let quantity = token.dropFirst(op.count)
        let digits = quantity.prefix { $0.isNumber || $0 == "." }
        let units: [String: Double] = [
            "": 1, "b": 1, "kb": 1e3, "mb": 1e6, "gb": 1e9, "tb": 1e12,
            "kib": 1024, "mib": 1_048_576, "gib": 1_073_741_824, "tib": 1_099_511_627_776
        ]
        guard let number = Double(digits), let unit = units[String(quantity.dropFirst(digits.count))],
              (number * unit).isFinite else { return nil }
        guard ["", "=", ">", ">=", "<", "<="].contains(String(op)) else { return nil }
        self.op = op.isEmpty ? "=" : String(op)
        self.bytes = number * unit
    }

    func matches(_ size: Int64) -> Bool {
        let value = Double(size)
        switch op {
        case ">": return value > bytes
        case ">=": return value >= bytes
        case "<": return value < bytes
        case "<=": return value <= bytes
        default: return value == bytes
        }
    }
}
