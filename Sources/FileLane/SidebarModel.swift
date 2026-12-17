import Foundation
import Observation
import FileLaneCore

@Observable @MainActor
final class SidebarModel {
    private let defaults: UserDefaults
    let tree: DirectoryTree
    let volumes = VolumeList()
    let favoriteRows = NSHashTable<FavoriteRowSurface>.weakObjects()
    var isVisible = true {
        didSet { updateMonitoring() }
    }
    var width: CGFloat? {
        didSet {
            if let width { defaults.set(Double(width), forKey: "sidebarWidth") }
            else { defaults.removeObject(forKey: "sidebarWidth") }
        }
    }
    private(set) var collapsed: Set<SidebarSection> {
        didSet {
            defaults.set(collapsed.map(\.rawValue).sorted(), forKey: "collapsedSidebarSections")
            updateMonitoring()
        }
    }

    init(defaults: UserDefaults) {
        self.defaults = defaults
        tree = DirectoryTree(hidden: defaults.bool(forKey: "hidden"))
        width = (defaults.object(forKey: "sidebarWidth") as? Double).map { CGFloat($0) }
        collapsed = Set((defaults.stringArray(forKey: "collapsedSidebarSections") ?? [])
            .compactMap(SidebarSection.init(rawValue:)))
        updateMonitoring()
    }

    func toggle(_ section: SidebarSection) {
        collapsed.formSymmetricDifference([section])
    }

    func show(_ section: SidebarSection) {
        if collapsed.contains(section) { collapsed.remove(section) }
    }

    private func updateMonitoring() {
        tree.suspend(isVisible ? collapsed : Set(SidebarSection.allCases))
    }
}

enum SidebarSizing {
    static let minimum: CGFloat = 190
    static let maximum: CGFloat = 420

    static func width(_ preference: CGFloat?, window: CGFloat, split: Bool) -> CGFloat {
        let ideal = min(265, max(minimum, (window * 0.197).rounded()))
        let limit = min(maximum, window - (split ? 630 : 530))
        let requested = preference.flatMap { $0.isFinite ? $0 : nil } ?? ideal
        return min(max(minimum, limit), max(minimum, requested))
    }
}

enum FavoritePosition: Equatable {
    case before(URL), after(URL), end

    static func reorder(_ source: URL, over target: URL, in list: [URL]) -> Self? {
        guard let from = list.firstIndex(of: source), let to = list.firstIndex(of: target),
              from != to else { return nil }
        return from > to ? .before(target) : .after(target)
    }

    func inserting(_ folders: [URL], into existing: [URL]) -> [URL] {
        let additions = Self.unique(folders)
        guard !additions.isEmpty else { return existing }
        let moved = Set(additions.map(\.path))
        var result = existing.filter { !moved.contains($0.path) }
        let index: Int
        switch self {
        case .end: index = result.count
        case .before(let target), .after(let target):
            guard let targetIndex = result.firstIndex(where: { $0.path == target.path }) else { return existing }
            index = targetIndex + (self == .after(target) ? 1 : 0)
        }
        result.insert(contentsOf: additions, at: index)
        return result
    }

    static func unique(_ urls: [URL]) -> [URL] {
        var paths = Set<String>()
        return urls.filter(\.isFileURL).map(\.asFolder).filter { paths.insert($0.path).inserted }
    }
}

extension Workspace {
    func moveFavorite(_ folder: URL, by delta: Int) {
        guard let index = favorites.firstIndex(of: folder), favorites.indices.contains(index + delta) else { return }
        let target = favorites[index + delta]
        insertFavorites([folder], at: delta > 0 ? .after(target) : .before(target))
    }

    func insertFavorites(_ folders: [URL], at placement: FavoritePosition) {
        let updated = placement.inserting(folders, into: favorites)
        if favorites != updated { favorites = updated }
        sidebar = true
        navigation.show(.favorites)
    }

    func addDroppedFavorites(_ urls: [URL], at placement: FavoritePosition) async {
        let folders = await Task.detached(priority: .userInitiated) {
            OpenTarget.resolve(urls).compactMap { request -> URL? in
                guard case .folder(let folder) = request,
                      (try? folder.resolvingSymlinksInPath().resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
                else { return nil }
                return folder
            }
        }.value
        guard !folders.isEmpty else { speak(tr("请拖入可访问的文件夹")); return }
        insertFavorites(folders, at: placement)
    }
}
