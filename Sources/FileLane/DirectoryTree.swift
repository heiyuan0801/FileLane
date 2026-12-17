import Foundation
import Observation
import FileLaneCore

enum SidebarSection: String, CaseIterable, Hashable {
    case tabs, favorites, places, volumes

    var title: String {
        switch self {
        case .tabs: return tr("标签页")
        case .favorites: return tr("收藏")
        case .places: return tr("常用位置")
        case .volumes: return tr("磁盘")
        }
    }
}

/// A path can appear under Home, a volume and a favorite. Expanding one copy
/// must not unexpectedly expand the others, even after reordering favorites.
struct FolderNode: Hashable, Identifiable, Sendable {
    let section: SidebarSection
    let root: URL
    let url: URL
    let depth: Int

    init(_ section: SidebarSection, _ root: URL) {
        self.section = section
        self.root = root.asFolder
        url = self.root
        depth = 0
    }

    private init(parent: Self, child: URL) {
        section = parent.section
        root = parent.root
        url = child
        depth = parent.depth + 1
    }

    func child(_ url: URL) -> Self { Self(parent: self, child: url) }
    var id: Self { self }

    func contains(_ candidate: URL) -> Bool {
        let path = url.path
        return path == "/" || candidate.path == path || candidate.path.hasPrefix(path + "/")
    }

    func contains(_ node: Self) -> Bool {
        section == node.section && root == node.root && contains(node.url)
    }
}

enum FolderChildren {
    /// Read exactly one level, without opening descendants or following links.
    /// Present the logical path in the sidebar even for /tmp and linked roots.
    static func read(_ parent: URL, hidden: Bool) throws -> [URL] {
        try Task.checkCancellation()
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey]
        let list = try FileManager.default.contentsOfDirectory(at: parent, includingPropertiesForKeys: Array(keys),
                                                              options: hidden ? [] : [.skipsHiddenFiles])
        var folders = [URL]()
        for path in list {
            try Task.checkCancellation()
            guard let values = try? path.resourceValues(forKeys: keys),
                  values.isDirectory == true, values.isPackage != true, values.isSymbolicLink != true else { continue }
            folders.append(parent.appendingPathComponent(path.lastPathComponent, isDirectory: true))
        }
        try folders.sort {
            try Task.checkCancellation()
            return $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }
        return folders
    }
}

@Observable @MainActor
final class DirectoryTree {
    enum Status: Equatable {
        case reading, empty, failed
    }

    @Observable @MainActor
    fileprivate final class Branch {
        var children: [URL]?
        var failed = false
        @ObservationIgnored var monitor: FolderMonitor?
        @ObservationIgnored var task: Task<Void, Never>?
        @ObservationIgnored var debounce: Task<Void, Never>?

        func stop() {
            task?.cancel()
            debounce?.cancel()
            task = nil
            debounce = nil
            monitor = nil
        }
        deinit { task?.cancel(); debounce?.cancel() }
    }

    private var branches: [FolderNode: Branch] = [:]
    @ObservationIgnored private var suspended = Set<SidebarSection>()
    private var hidden: Bool
    private let read: @Sendable (URL, Bool) throws -> [URL]

    init(hidden: Bool = false, read: @escaping @Sendable (URL, Bool) throws -> [URL] = { try FolderChildren.read($0, hidden: $1) }) {
        self.hidden = hidden
        self.read = read
    }

    func expanded(_ node: FolderNode) -> Bool { branches[node] != nil }

    func status(_ node: FolderNode) -> Status? {
        guard let branch = branches[node] else { return nil }
        if branch.failed { return .failed }
        guard let children = branch.children else { return .reading }
        return children.isEmpty ? .empty : nil
    }

    func visible(_ root: FolderNode) -> [FolderNode] {
        var stack = [root]
        var rows = [FolderNode]()
        while let next = stack.popLast() {
            rows.append(next)
            if let children = branches[next]?.children {
                for child in children.reversed() { stack.append(next.child(child)) }
            }
        }
        return rows
    }

    func toggle(_ node: FolderNode) {
        if expanded(node) { collapse(node) }
        else { expand(node) }
    }

    func expand(_ node: FolderNode) {
        guard !suspended.contains(node.section), branches[node] == nil else { return }
        branches[node] = Branch()
        refresh(node)
    }

    func collapse(_ node: FolderNode) {
        prune { node.contains($0) }
    }

    func hasExpandedFolders(in section: SidebarSection) -> Bool {
        branches.keys.contains { $0.section == section }
    }

    func collapseAll(in section: SidebarSection) {
        prune { $0.section == section }
    }

    /// Keep the expanded paths for a hidden section, but release the open
    /// directory descriptors and rescan when the section becomes visible.
    func suspend(_ sections: Set<SidebarSection>) {
        let changed = suspended.symmetricDifference(sections)
        suspended = sections
        for (node, branch) in branches where changed.contains(node.section) {
            if sections.contains(node.section) { branch.stop() }
            else { refresh(node) }
        }
    }

    func removeMissingRoots(_ roots: [URL], from section: SidebarSection) {
        let paths = Set(roots.map(\.path))
        prune { $0.section == section && !paths.contains($0.root.path) }
    }

    private func prune(_ matches: (FolderNode) -> Bool) {
        for key in branches.keys.filter(matches) {
            branches.removeValue(forKey: key)?.stop()
        }
    }

    func reload(hidden: Bool) {
        self.hidden = hidden
        for node in branches.keys { refresh(node) }
    }

    func refresh(_ node: FolderNode) {
        guard !suspended.contains(node.section), let branch = branches[node] else { return }
        branch.task?.cancel()
        branch.debounce?.cancel()
        branch.failed = false
        let hidden = hidden, read = read
        branch.task = Task { [weak self, weak branch] in
            let scan = Task.detached(priority: .userInitiated) { try read(node.url, hidden) }
            let result = await withTaskCancellationHandler {
                await scan.result
            } onCancel: { scan.cancel() }
            guard !Task.isCancelled, let self, let branch, branches[node] === branch else { return }
            let old = branch.children
            switch result {
            case .success(let children):
                if branch.children != children { branch.children = children }
                if branch.monitor == nil {
                    branch.monitor = FolderMonitor(url: node.url) { [weak self, weak branch] in
                        guard let branch else { return }
                        branch.debounce?.cancel()
                        branch.debounce = Task { [weak self] in
                            do { try await Task.sleep(for: .milliseconds(220)) } catch { return }
                            self?.refresh(node)
                        }
                    }
                }
            case .failure:
                branch.monitor = nil
                branch.children = nil
                branch.failed = true
            }
            if let old, !old.isEmpty {
                let retained = Set(branch.children ?? [])
                for removed in old where !retained.contains(removed) {
                    let child = node.child(removed)
                    if expanded(child) { collapse(child) }
                }
            }
        }
    }

    /// Only expand the ancestors of the requested location, starting from
    /// its closest sidebar root. Respect collapsed nodes and hidden files.
    static func bestRoot(for target: URL, in roots: [FolderNode]) -> FolderNode? {
        roots.filter { $0.contains(target) }.max { $0.url.path.count < $1.url.path.count }
    }

    func reveal(_ target: URL, from root: FolderNode) async -> FolderNode? {
        guard root.contains(target) else { return nil }
        var current = root
        for component in target.pathComponents.dropFirst(root.url.pathComponents.count) {
            guard !Task.isCancelled else { return nil }
            let hadListing = branches[current]?.children != nil
            expand(current)
            guard let branch = branches[current] else { return nil }
            await branch.task?.value
            // A folder may have just been created, before the debounced
            // monitor notification arrives. Refresh only a stale ancestor.
            if hadListing, !Task.isCancelled, branches[current] === branch,
               let children = branch.children, !children.contains(where: { $0.lastPathComponent == component }) {
                refresh(current)
                await branch.task?.value
            }
            guard !Task.isCancelled, !suspended.contains(current.section), branches[current] === branch,
                  let child = branch.children?.first(where: { $0.lastPathComponent == component }) else { return nil }
            current = current.child(child)
        }
        return current
    }
}
