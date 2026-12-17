import Foundation
import Observation
import FileLaneCore

struct MountedVolume: Identifiable, Equatable, Sendable {
    let url: URL
    var name: String?
    var free: Int64?
    var capacity: Int64?
    var internalDisk = false
    var network = false
    var readOnly = false
    var checked = false
    var id: URL { url }

    var title: String { name ?? url.title }
    var symbol: String {
        if network { return "network" }
        return internalDisk || url.path == "/" ? "internaldrive.fill" : "externaldrive.fill"
    }
    var usedFraction: Double? {
        guard let free, free >= 0, let capacity, capacity > 0 else { return nil }
        return min(1, max(0, 1 - Double(free) / Double(capacity)))
    }
    var availableText: String {
        guard let free, free >= 0 else { return checked ? tr("空间信息不可用") : tr("正在读取…") }
        return tr("%@ 可用", fileBytes(free))
    }
    var capacityText: String {
        guard let free, free >= 0, let capacity, capacity > 0 else { return availableText }
        return tr("%@ 可用，共 %@", fileBytes(free), fileBytes(capacity))
    }

    static func mountedURLs() -> [URL] {
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil,
                                                       options: [.skipHiddenVolumes]) ?? []
        var known = Set<String>()
        return urls.filter { ($0.path == "/" || $0.path.hasPrefix("/Volumes/")) && known.insert($0.path).inserted }
            .map(\.asFolder)
            .sorted {
                if $0.path == "/" || $1.path == "/" { return $0.path == "/" && $1.path != "/" }
                return $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
            }
    }

    static func read(_ url: URL) -> Self {
        var value = Self(url: url)
        value.checked = true
        // New URLs avoid reusing stale resource values cached by Foundation.
        let current = URL(fileURLWithPath: url.path, isDirectory: true)
        let stats = try? current.resourceValues(forKeys: [
            .volumeAvailableCapacityKey, .volumeTotalCapacityKey, .volumeNameKey,
            .volumeIsInternalKey, .volumeIsLocalKey, .volumeIsReadOnlyKey
        ])
        value.name = stats?.volumeName
        value.free = stats?.volumeAvailableCapacity.map(Int64.init)
        value.capacity = stats?.volumeTotalCapacity.map(Int64.init)
        value.internalDisk = stats?.volumeIsInternal == true
        value.network = stats?.volumeIsLocal == false
        value.readOnly = stats?.volumeIsReadOnly == true
        return value
    }
}

@Observable @MainActor
final class VolumeList {
    private(set) var items = [MountedVolume]()
    @ObservationIgnored private var scan: Task<Void, Never>?
    @ObservationIgnored private var probes: [URL: Task<Void, Never>] = [:]
    private let read: @Sendable (URL) -> MountedVolume

    init(read: @escaping @Sendable (URL) -> MountedVolume = { MountedVolume.read($0) }) {
        self.read = read
    }

    func refresh() {
        scan?.cancel()
        scan = Task { [weak self] in
            let urls = await Task.detached(priority: .utility) { MountedVolume.mountedURLs() }.value
            if !Task.isCancelled { self?.update(urls) }
        }
    }

    func reading(for pane: Pane) -> MountedVolume? {
        guard let url = pane.volumeURL else { return nil }
        return items.first { $0.url == url }
    }

    // Share the latest reading with the sidebar, status bar and inspector.
    // Otherwise loading two panes a few seconds apart can show different
    // free space for the same filesystem.
    func sync(_ pane: Pane) {
        guard let url = pane.volumeURL, let free = pane.available, free >= 0,
              let index = items.firstIndex(where: { $0.url == url }) else { return }
        var value = items[index]
        value.free = free
        value.capacity = pane.capacity ?? value.capacity
        if value != items[index] { items[index] = value }
    }

    /// Publish the mount list immediately. A slow share must not block capacity
    /// readings on other drives, or overwrite results after an unmount.
    func update(_ urls: [URL]) {
        let mounted = Set(urls)
        for old in probes.keys.filter({ !mounted.contains($0) }) {
            probes.removeValue(forKey: old)?.cancel()
        }
        let previous = Dictionary(uniqueKeysWithValues: items.map { ($0.url, $0) })
        let fresh = urls.map { previous[$0] ?? MountedVolume(url: $0) }
        if items != fresh { items = fresh }
        let read = read
        for url in urls where probes[url] == nil {
            probes[url] = Task { [weak self] in
                let value = await Task.detached(priority: .utility) { read(url) }.value
                guard !Task.isCancelled, let self else { return }
                probes[url] = nil
                if let index = items.firstIndex(where: { $0.url == url }), items[index] != value {
                    items[index] = value
                }
            }
        }
    }
}
