import Foundation

public enum Spotlight {
    static let candidateLimit = 2_000

    /// A one-shot snapshot of Spotlight's local computer scope. The cap applies
    /// before checking the current file metadata, so the result may be smaller.
    @MainActor
    public static func search(query: String, showHidden: Bool, sort: SortKey,
                              ascending: Bool, foldersFirst: Bool = true) async throws -> (items: [FileItem], limited: Bool) {
        try Task.checkCancellation()
        guard query.utf8.count <= 4096, !query.contains("\0") else { throw Failure.invalid }
        let filter = SearchFilter(query)
        guard !filter.isEmpty else { return ([], false) }
        guard filter.terms.count + filter.extensions.count + filter.sizes.count <= 64 else {
            throw Failure.invalid
        }
        let snapshot = try await Lookup().gather(filter)
        try Task.checkCancellation()
        let task = Task.detached(priority: .userInitiated) {
            try materialize(snapshot.paths, filter: filter, showHidden: showHidden,
                            sort: sort, ascending: ascending, foldersFirst: foldersFirst)
        }
        let items = try await withTaskCancellationHandler {
            try await task.value
        } onCancel: { task.cancel() }
        try Task.checkCancellation()
        return (items, snapshot.limited)
    }

    static func materialize(_ paths: [String], filter: SearchFilter, showHidden: Bool,
                            sort: SortKey, ascending: Bool, foldersFirst: Bool = true) throws -> [FileItem] {
        var items: [FileItem] = []
        var seen: Set<String> = []
        for path in paths {
            try Task.checkCancellation()
            guard path.hasPrefix("/"), seen.insert(path).inserted else { continue }
            autoreleasepool {
                let url = URL(fileURLWithPath: path, isDirectory: false)
                if !showHidden && (url.pathComponents.contains { $0.hasPrefix(".") }
                    || (try? url.resourceValues(forKeys: [.isHiddenKey]).isHidden) == true) { return }
                if let item = Catalog.fileItem(at: url, filter: filter) {
                    items.append(item)
                }
            }
        }
        try Catalog.sortItems(&items, by: sort, ascending: ascending, foldersFirst: foldersFirst)
        return items
    }

    // Always bind values. A search fragment must never become predicate syntax.
    static func predicate(_ filter: SearchFilter) -> NSPredicate {
        var conditions = filter.terms.map {
            NSPredicate(format: "%K CONTAINS[cd] %@", NSMetadataItemFSNameKey, $0)
        }
        if !filter.extensions.isEmpty {
            let alternatives = filter.extensions.map {
                NSPredicate(format: "%K ENDSWITH[cd] %@", NSMetadataItemFSNameKey, "." + $0)
            }
            // NSMetadataQuery rejects compound predicates with a single operand.
            conditions.append(alternatives.count == 1 ? alternatives[0]
                              : NSCompoundPredicate(orPredicateWithSubpredicates: alternatives))
        }
        if let folders = filter.directories {
            conditions.append(folders
                ? NSPredicate(format: "%K == %@ OR %K == %@", NSMetadataItemContentTypeKey, "public.folder",
                              NSMetadataItemContentTypeKey, "public.symlink")
                : NSPredicate(format: "%K != %@", NSMetadataItemContentTypeKey, "public.folder"))
        }
        for rule in filter.sizes {
            // SizeRule accepts a closed set of comparison operators.
            let format: String
            switch rule.op {
            case ">": format = "%K > %@"
            case ">=": format = "%K >= %@"
            case "<": format = "%K < %@"
            case "<=": format = "%K <= %@"
            default: format = "%K == %@"
            }
            conditions.append(NSPredicate(format: format, NSMetadataItemFSSizeKey, NSNumber(value: rule.bytes)))
        }
        return conditions.count == 1 ? conditions[0] : NSCompoundPredicate(andPredicateWithSubpredicates: conditions)
    }

    enum Failure: LocalizedError {
        case invalid, unavailable, timedOut
        var errorDescription: String? {
            switch self {
            case .invalid: return tr("搜索条件过长或无效，请简化关键词。")
            case .unavailable: return tr("无法启动 Spotlight，请检查系统的搜索设置。")
            case .timedOut: return tr("Spotlight 搜索超时，请缩小搜索范围或重试。")
            }
        }
    }
}

/// NSMetadataQuery must start on its operation queue. All mutable state, observer
/// callbacks and result access are confined to that same serial queue.
private final class Lookup: @unchecked Sendable {
    typealias Snapshot = (paths: [String], limited: Bool)
    private let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
        return queue
    }()
    private let query = NSMetadataQuery()
    private var observers = [NSObjectProtocol]()
    private var continuation: CheckedContinuation<Snapshot, Error>?
    private var timeout: Task<Void, Never>?
    private var finished = false

    func gather(_ filter: SearchFilter) async throws -> Snapshot {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { completion in
                queue.addOperation { [self] in
                    guard !finished else { completion.resume(throwing: CancellationError()); return }
                    continuation = completion
                    query.operationQueue = queue
                    query.predicate = Spotlight.predicate(filter)
                    query.searchScopes = [NSMetadataQueryLocalComputerScope]
                    query.notificationBatchingInterval = 0.15
                    observe(.NSMetadataQueryDidFinishGathering, final: true)
                    observe(.NSMetadataQueryGatheringProgress, final: false)
                    timeout = Task { [weak self] in
                        do { try await Task.sleep(for: .seconds(10)) } catch { return }
                        self?.cancel(Spotlight.Failure.timedOut)
                    }
                    if !query.start() { finish(Spotlight.Failure.unavailable) }
                }
            }
        } onCancel: { self.cancel(CancellationError()) }
    }

    private func observe(_ name: Notification.Name, final: Bool) {
        observers.append(NotificationCenter.default.addObserver(forName: name, object: query, queue: queue) {
            [weak self] _ in
            guard let self, !self.finished else { return }
            if final || self.query.resultCount > Spotlight.candidateLimit { self.finish(nil) }
        })
    }

    private func cancel(_ error: Error) {
        queue.addOperation { [self] in finish(error) }
    }

    private func finish(_ error: Error?) {
        guard !finished else { return }
        finished = true
        timeout?.cancel()
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers.removeAll()
        if query.isStarted { query.stop() }
        defer { continuation = nil }
        if let error {
            continuation?.resume(throwing: error)
            return
        }
        let count = query.resultCount
        let paths = (0..<min(count, Spotlight.candidateLimit)).compactMap { index -> String? in
            let metadata = query.result(at: index) as? NSMetadataItem
            return metadata?.value(forAttribute: NSMetadataItemPathKey) as? String
        }
        continuation?.resume(returning: (paths, count > Spotlight.candidateLimit))
    }
}
