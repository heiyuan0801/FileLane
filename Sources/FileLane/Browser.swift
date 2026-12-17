import AppKit
import Observation
import UniformTypeIdentifiers
import FileLaneCore

enum SearchScope: Hashable {
    case folder, descendants, mac
}

enum Layout: String, CaseIterable {
    case details = "列表", icons = "图标", photos = "照片"
    var symbol: String {
        switch self {
        case .details: return "list.bullet"
        case .icons: return "square.grid.2x2"
        case .photos: return "photo.on.rectangle"
        }
    }
}

extension URL {
    var title: String {
        if path == "/" { return FileManager.default.displayName(atPath: "/") }
        if path == NSHomeDirectory() { return NSUserName() }
        if deletingLastPathComponent().path == NSHomeDirectory() {
            return ["Desktop": tr("桌面"), "Downloads": tr("下载"), "Pictures": tr("图片"),
                    "Documents": tr("文稿"), "Movies": tr("影片"), "Music": tr("音乐"),
                    "Public": tr("公共"), "Library": tr("资源库")][lastPathComponent] ?? lastPathComponent
        }
        if path == "/Applications" { return tr("应用程序") }
        if path == "/Users" { return tr("用户") }
        return lastPathComponent
    }
    var asFolder: URL { URL(fileURLWithPath: standardizedFileURL.path, isDirectory: true) }
}

private struct ViewOptions: Codable {
    var layout = Layout.details.rawValue
    var sort = SortKey.name.rawValue
    var ascending = true
    var foldersFirst: Bool?
    var customSort: Bool?
    var stamp = Date()
}

final class FolderMonitor {
    private var source: DispatchSourceFileSystemObject?
    init(url: URL, reload: @escaping () -> Void) {
        let fd = open(url.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .delete, .rename, .attrib, .revoke], queue: .main
        )
        source.setEventHandler(handler: reload)
        source.setCancelHandler { close(fd) }
        self.source = source
        source.resume()
    }
    deinit { source?.cancel() }
}

@Observable @MainActor
final class Pane: Identifiable, SortableListing {
    let id = UUID()
    private(set) var directory: URL
    private(set) var backStack: [URL] = []
    private(set) var forwardStack: [URL] = []
    private(set) var items: [FileItem] = []
    private(set) var version = 0
    private(set) var loading = false
    private(set) var error: String?
    private(set) var available: Int64?
    private(set) var capacity: Int64?
    private(set) var volumeName: String?
    private(set) var volumeURL: URL?
    private(set) var layout: Layout = .details
    private(set) var ordering = FileOrder()
    private(set) var usesDefaultOrder = true
    var query = "" { didSet { if query != oldValue { load(delay: 220, clear: true) } } }
    var scope = SearchScope.folder { didSet { if searching && scope != oldValue { load(clear: true) } } }
    var globalSearch: Bool { scope == .mac && searching }
    private(set) var resultsLimited = false
    var hidden: Bool { didSet { if hidden != oldValue && visible { load() } } }
    var selection = Set<URL>()
    var focusToken = 0
    var searching: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var selected: [FileItem] { selection.isEmpty ? [] : items.filter { selection.contains($0.url) } }
    var paths: [URL] { selected.map(\.url) }

    @ObservationIgnored private let defaults: UserDefaults
    private let desktop: Bool
    @ObservationIgnored private var monitor: FolderMonitor?
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var refreshTimer: Task<Void, Never>?
    @ObservationIgnored private var pendingSelection: [URL]?
    // When SwiftUI replaces a localized view it can attach the new one
    // before detaching the old one. Each view owns its own observation.
    @ObservationIgnored private var observers = Set<UUID>()
    private var visible: Bool { !observers.isEmpty }

    init(_ url: URL, defaults: UserDefaults, desktop: Bool = false) {
        self.desktop = desktop
        self.defaults = defaults
        directory = url.asFolder
        hidden = !desktop && defaults.bool(forKey: "hidden")
        restoreOptions()
    }

    func appear(observer: UUID? = nil) {
        guard observers.insert(observer ?? id).inserted, observers.count == 1 else { return }
        load()
    }

    func disappear(observer: UUID? = nil) {
        observers.remove(observer ?? id)
        guard !visible else { return }
        monitor = nil
        refreshTimer?.cancel()
        worker?.cancel()
        loading = false
    }

    private func restoreOptions() {
        if desktop {
            layout = .icons
            if let data = defaults.data(forKey: "desktop.order"), let saved = try? JSONDecoder().decode(FileOrder.self, from: data) {
                ordering = saved
                usesDefaultOrder = false
            } else { ordering = FileOrder.load(from: defaults) }
            return
        }
        let saved = options()[directory.path]
        layout = saved.flatMap { Layout(rawValue: $0.layout) } ?? .details
        // Entries saved before 0.3 already contain a sort key. Keep it on upgrade.
        if let saved, saved.customSort != false {
            usesDefaultOrder = false
            ordering = FileOrder(key: SortKey(rawValue: saved.sort) ?? .name,
                                 ascending: saved.ascending, foldersFirst: saved.foldersFirst ?? true)
        } else {
            usesDefaultOrder = true
            ordering = FileOrder.load(from: defaults)
        }
    }

    private func options() -> [String: ViewOptions] {
        guard let data = defaults.data(forKey: "views") else { return [:] }
        return (try? JSONDecoder().decode([String: ViewOptions].self, from: data)) ?? [:]
    }

    private func saveOptions() {
        if desktop {
            if usesDefaultOrder { defaults.removeObject(forKey: "desktop.order") }
            else { defaults.set(try? JSONEncoder().encode(ordering), forKey: "desktop.order") }
            return
        }
        var prefs = options()
        prefs[directory.path] = ViewOptions(layout: layout.rawValue, sort: sort.rawValue, ascending: ascending,
                                            foldersFirst: foldersFirst, customSort: !usesDefaultOrder)
        if prefs.count > 250, let oldest = prefs.min(by: { $0.value.stamp < $1.value.stamp }) {
            prefs.removeValue(forKey: oldest.key)
        }
        defaults.set(try? JSONEncoder().encode(prefs), forKey: "views")
    }

    /// A Finder reveal must be visible even if the folder was last viewed as
    /// photos. Do not overwrite the user's saved view or hidden-file defaults.
    func revealFiles(_ urls: [URL]) {
        if layout == .photos { layout = .icons }
        if urls.contains(where: { $0.lastPathComponent.hasPrefix(".") }) { hidden = true }
        load(selecting: urls)
    }

    func setLayout(_ value: Layout) {
        let filterChanged = (layout == .photos) != (value == .photos)
        layout = value
        if filterChanged { load(clear: true) }
        saveOptions()
    }

    func resetOrder() {
        usesDefaultOrder = true
        inheritOrder(FileOrder.load(from: defaults))
        saveOptions()
    }

    func inheritOrder(_ value: FileOrder) {
        guard usesDefaultOrder, value != ordering else { return }
        ordering = value
        if visible || !items.isEmpty { resort() }
    }

    func applyOrder(_ value: FileOrder) {
        guard value != ordering else { return }
        usesDefaultOrder = false
        ordering = value
        saveOptions()
        resort()
    }

    func refreshLanguage() {
        guard sort == .kind else { return }
        if loading { load() }
        else { resort() }
    }

    private func resort() {
        // An in-flight scan or sort will reconcile with the most recent order.
        guard !loading, !items.isEmpty else { return }
        loading = true
        worker = Task { [weak self] in
            guard let self else { return }
            defer { if !Task.isCancelled { self.loading = false } }
            do {
                let result = try await reconcile(items, sortedBy: nil)
                try Task.checkCancellation()
                items = result
                version += 1
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    func go(_ target: URL, selecting: [URL] = []) {
        if target.asFolder.path != directory.path {
            backStack.append(directory)
            if backStack.count > 150 { backStack.removeFirst() }
            forwardStack.removeAll()
        }
        enter(target, selecting: selecting)
    }

    func back() {
        guard let url = backStack.popLast() else { return }
        forwardStack.append(directory)
        enter(url)
    }

    func forward() {
        guard let url = forwardStack.popLast() else { return }
        backStack.append(directory)
        enter(url)
    }

    func up() {
        guard directory.path != "/" else { return }
        go(directory.deletingLastPathComponent(), selecting: [directory])
    }

    private func enter(_ target: URL, selecting: [URL] = []) {
        monitor = nil
        refreshTimer?.cancel()
        query = ""
        scope = .folder
        directory = target.asFolder
        available = nil
        capacity = nil
        volumeName = nil
        volumeURL = nil
        pendingSelection = selecting
        restoreOptions()
        load(clear: true)
        focusToken += 1
    }

    private func changed() {
        refreshTimer?.cancel()
        refreshTimer = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
            self?.load()
        }
    }

    func load(delay: Int = 0, clear: Bool = false, selecting: [URL]? = nil) {
        worker?.cancel()
        if clear {
            items = []
            selection = []
            version += 1
        }
        if let selecting { pendingSelection = selecting }
        loading = true
        error = nil
        let photos = layout == .photos, global = globalSearch
        resultsLimited = false
        let url = directory, hidden = hidden, filter = query, deep = scope == .descendants
        let order = ordering
        worker = Task { [weak self] in
            do {
                if delay > 0 { try await Task.sleep(for: .milliseconds(delay)) }
                let scan = Task.detached(priority: .userInitiated) {
                    var list: [FileItem]
                    var limited = false
                    if global {
                        (list, limited) = try await Spotlight.search(query: filter, showHidden: hidden, sort: order.key, ascending: order.ascending,
                                                foldersFirst: order.foldersFirst)
                    } else {
                        list = try Catalog.list(url, showHidden: hidden, query: filter,
                                                recursive: deep, sort: order.key, ascending: order.ascending,
                                                foldersFirst: order.foldersFirst)
                    }
                    if photos {
                        var formats = [String: Bool]()
                        list = try list.filter { item in
                            try Task.checkCancellation()
                            guard !item.isDirectory else { return false }
                            let ext = item.url.pathExtension.lowercased()
                            if let image = formats[ext] { return image }
                            let image = UTType(filenameExtension: ext)?.conforms(to: .image) == true
                            formats[ext] = image
                            return image
                        }
                    }
                    let volume = try? URL(fileURLWithPath: url.path, isDirectory: true)
                        .resourceValues(forKeys: [.volumeAvailableCapacityKey, .volumeTotalCapacityKey, .volumeNameKey, .volumeURLKey])
                    return (list, volume?.volumeAvailableCapacity.map(Int64.init),
                            volume?.volumeTotalCapacity.map(Int64.init), volume?.volumeName, volume?.volume?.asFolder, limited)
                }
                let (rows, free, total, volume, volumeURL, limited) = try await withTaskCancellationHandler {
                    try await scan.value
                } onCancel: { scan.cancel() }
                try Task.checkCancellation()
                guard let self else { return }
                let result = try await self.reconcile(rows, sortedBy: order)
                try Task.checkCancellation()
                self.items = result
                self.available = free
                self.capacity = total
                self.volumeName = volume
                self.volumeURL = volumeURL
                self.resultsLimited = limited
                if let pending = self.pendingSelection {
                    let paths = Set(pending.map(\.path))
                    self.selection = paths.isEmpty ? [] : Set(result.lazy.filter { paths.contains($0.url.path) }.map(\.url))
                    self.pendingSelection = nil
                } else if !self.selection.isEmpty {
                    self.selection.formIntersection(result.map(\.url))
                }
                if self.visible && self.monitor == nil {
                    self.monitor = FolderMonitor(url: url) { [weak self] in self?.changed() }
                }
                self.loading = false
                self.version += 1
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.loading = false
                self.items = []
                self.selection = []
                self.monitor = nil
                self.error = error.localizedDescription
                self.version += 1
            }
        }
    }
}

@Observable @MainActor
final class BrowserTab: Identifiable {
    let id = UUID()
    var first: Pane
    var second: Pane?
    var right = false
    var comparing = false
    var active: Pane { right ? (second ?? first) : first }
    var opposite: Pane? { right ? first : second }
    var panes: [Pane] { [first, second].compactMap { $0 } }

    init(_ url: URL, defaults: UserDefaults) {
        first = Pane(url, defaults: defaults)
    }

    func focus(_ pane: Pane) {
        if right != (pane === second) { right = pane === second }
    }

    func split(_ defaults: UserDefaults, target: URL? = nil) {
        comparing = false
        if second == nil {
            second = Pane(target ?? first.directory, defaults: defaults)
            right = true
        } else {
            first = active
            second = nil
            right = false
        }
        active.focusToken += 1
    }
}
