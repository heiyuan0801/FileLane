import AppKit
import Observation
import UniformTypeIdentifiers
import FileLaneCore

/// Keep folder events separate from the archive viewer. A directory called
/// "Inbox.zip" is still a folder. Resolve metadata off the main thread.
enum OpenTarget: Equatable, Sendable {
    case folder(URL)
    case archive(URL)

    static func resolve(_ urls: [URL]) -> [Self] {
        var seen = Set<String>()
        return urls.compactMap { source in
            guard source.isFileURL, !source.path.isEmpty else { return nil }
            let url = source.standardizedFileURL
            guard seen.insert(url.path).inserted else { return nil }
            let attrs = try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
            if attrs?.isDirectory ?? source.hasDirectoryPath {
                guard attrs?.isPackage != true else { return nil }
                return .folder(url.asFolder)
            }
            return Archives.supports(url) ? .archive(url) : nil
        }
    }

    var container: URL {
        switch self {
        case .folder(let url): return url
        case .archive(let url): return url.deletingLastPathComponent()
        }
    }
}

extension Workspace {
    /// Select the first requested folder, reusing an existing non-search pane.
    /// An external open must not replace an unrelated tab or a live search.
    func receive(_ targets: [OpenTarget]) {
        var first: (BrowserTab, Pane)?
        let previousCount = tabs.count
        for case .folder(let folder) in targets {
            let destination: (BrowserTab, Pane)
            if let existing = existingPane(for: folder) {
                destination = existing
            } else {
                let next = BrowserTab(folder, defaults: defaults)
                tabs.append(next)
                destination = (next, next.first)
            }
            if first == nil { first = destination }
        }
        if let (tab, pane) = first {
            tab.focus(pane)
            select(tab)
            if tabs.count > previousCount || targets.count > 1 {
                sidebar = true
                navigation.show(.tabs)
            }
        }
        for case .archive(let url) in targets { browseArchive(url) }
    }

    func existingPane(for folder: URL) -> (BrowserTab, Pane)? {
        if pane.directory.path == folder.path && !pane.searching { return (tab, pane) }
        for tab in [tab] + tabs {
            if let match = tab.panes.first(where: { !$0.searching && $0.directory.path == folder.path }) {
                return (tab, match)
            }
        }
        return nil
    }

    func openInFinder(_ directory: URL) {
        guard let finder = NSWorkspace.shared.urlForApplication(withBundleIdentifier: FolderApplication.finderID) else {
            showError(tr("找不到访达。"))
            return
        }
        openDocument(directory, with: finder)
    }
}

struct FolderApplication: Equatable {
    static let finderID = "com.apple.finder"
    let identifier: String
    let url: URL

    init(identifier: String, url: URL) {
        self.identifier = identifier
        self.url = url
    }

    init?(_ url: URL?) {
        guard let url, let id = Bundle(url: url)?.bundleIdentifier else { return nil }
        self.init(identifier: id, url: url)
    }

    var title: String {
        if identifier == Self.finderID { return tr("访达") }
        if identifier == Bundle.main.bundleIdentifier { return tr("FileLane") }
        return url.deletingPathExtension().lastPathComponent
    }
}

/// The production client operates only on public.folder. Do not claim
/// public.directory (includes packages), URL schemes, or file-viewer services.
@MainActor
struct FolderAssociationClient {
    var application: FolderApplication?
    var current: () -> FolderApplication?
    var lookup: (String) -> FolderApplication?
    var setDefault: (URL) async throws -> Void

    static var system: Self {
        let bundle = Bundle.main
        let types = bundle.object(forInfoDictionaryKey: "CFBundleDocumentTypes") as? [[String: Any]] ?? []
        let handlesFolders = types.contains {
            ($0["LSItemContentTypes"] as? [String])?.contains(UTType.folder.identifier) == true
        }
        let workspace = NSWorkspace.shared
        return Self(application: handlesFolders && bundle.bundleURL.pathExtension == "app"
                       ? FolderApplication(bundle.bundleURL) : nil,
                    current: { FolderApplication(workspace.urlForApplication(toOpen: UTType.folder)) },
                    lookup: { FolderApplication(workspace.urlForApplication(withBundleIdentifier: $0)) },
                    setDefault: { try await workspace.setDefaultApplication(at: $0, toOpen: UTType.folder) })
    }
}

@Observable @MainActor
final class FolderAssociation {
    struct Change: Identifiable {
        let id = UUID()
        let before: FolderApplication?
        let target: FolderApplication
    }

    private static let previousKey = "previousFolderApplication"
    private let defaults: UserDefaults
    private let client: FolderAssociationClient
    private(set) var current: FolderApplication?
    private(set) var restoreTarget: FolderApplication?
    private(set) var changing = false
    private(set) var issue: String?

    init(defaults: UserDefaults, client: FolderAssociationClient) {
        self.defaults = defaults
        self.client = client
    }

    var available: Bool { client.application != nil }
    var enabled: Bool {
        guard let app = client.application else { return false }
        return current?.identifier == app.identifier
    }

    func refresh() {
        guard !changing else { return }
        current = client.current()
        restoreTarget = nil
        if enabled {
            if let prior = defaults.string(forKey: Self.previousKey),
               prior != client.application?.identifier {
                restoreTarget = client.lookup(prior)
            }
            if restoreTarget == nil { restoreTarget = client.lookup(FolderApplication.finderID) }
        }
    }

    func request(enable: Bool, finder: Bool = false) -> Change? {
        issue = nil
        refresh()
        guard available, !changing, enable != enabled else { return nil }
        let target = enable ? client.application : (finder ? client.lookup(FolderApplication.finderID) : restoreTarget)
        guard let target else { issue = tr("找不到访达。"); return nil }
        return Change(before: current, target: target)
    }

    /// Called only after explicit confirmation. Read back Launch Services even
    /// if the OS cancels or another app changes the association while we wait.
    func apply(_ change: Change) async {
        guard !changing, let app = client.application else { return }
        refresh()
        guard current == change.before else {
            issue = tr("默认应用已更改，请重新确认。")
            return
        }
        changing = true
        let failure: Error?
        do {
            try await client.setDefault(change.target.url)
            failure = nil
        } catch { failure = error }
        changing = false
        refresh()
        guard current?.identifier == change.target.identifier else {
            if let failure, (failure as NSError).code != NSUserCancelledError {
                issue = tr("无法更改默认应用。%@", failure.localizedDescription)
            } else {
                issue = tr("未更改默认应用。")
            }
            return
        }
        if change.target.identifier == app.identifier {
            defaults.set(change.before?.identifier ?? FolderApplication.finderID, forKey: Self.previousKey)
        } else {
            defaults.removeObject(forKey: Self.previousKey)
        }
        issue = nil
        refresh()
    }
}
