import AppKit
import XCTest
@testable import FileLane

@MainActor
private final class FakeFolderClient {
    let finder = FolderApplication(identifier: FolderApplication.finderID, url: URL(fileURLWithPath: "/Finder.app"))
    let other = FolderApplication(identifier: "test.other", url: URL(fileURLWithPath: "/Other.app"))
    let this = FolderApplication(identifier: "test.app", url: URL(fileURLWithPath: "/FileLane.app"))
    var selected: FolderApplication?
    var installed = true
    var cancel = false
    var noChange = false
    var calls: [URL] = []

    func client(packaged: Bool = true) -> FolderAssociationClient {
        .init(application: packaged ? this : nil, current: { self.selected }, lookup: { id in
            if id == self.finder.identifier { return self.finder }
            if id == self.other.identifier && self.installed { return self.other }
            return nil
        }, setDefault: { url in
            self.calls.append(url)
            if self.cancel { throw CocoaError(.userCancelled) }
            if self.noChange { return }
            self.selected = [self.this, self.finder, self.other].first { $0.url == url }
        })
    }
}

final class FolderOpeningTests: XCTestCase {
    private func preferences() throws -> UserDefaults {
        let key = "FileLane-Default-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: key))
        addTeardownBlock { UserDefaults(suiteName: key)?.removePersistentDomain(forName: key) }
        return defaults
    }

    @MainActor func testExplicitChangeAndRestoreOriginalAppAcrossRelaunch() async throws {
        let defaults = try preferences()
        let os = FakeFolderClient()
        os.selected = os.other
        let model = FolderAssociation(defaults: defaults, client: os.client())
        let change = try XCTUnwrap(model.request(enable: true))
        XCTAssertEqual(change.before, os.other)
        XCTAssertEqual(change.target, os.this)
        XCTAssertTrue(os.calls.isEmpty)
        await model.apply(change)
        XCTAssertTrue(model.enabled)
        XCTAssertNil(model.issue)
        let reopened = FolderAssociation(defaults: defaults, client: os.client())
        reopened.refresh()
        XCTAssertTrue(reopened.enabled)
        let restore = try XCTUnwrap(reopened.request(enable: false))
        XCTAssertEqual(restore.target, os.other)
        await reopened.apply(restore)
        XCTAssertFalse(reopened.enabled)
        XCTAssertEqual(os.selected, os.other)
        XCTAssertEqual(os.calls, [os.this.url, os.other.url])
    }

    @MainActor func testDeniedIgnoredAndStaleChangesDoNotPretendToSucceed() async throws {
        let defaults = try preferences()
        let os = FakeFolderClient()
        os.selected = os.finder
        let model = FolderAssociation(defaults: defaults, client: os.client())
        os.cancel = true
        let cancelled = try XCTUnwrap(model.request(enable: true))
        await model.apply(cancelled)
        XCTAssertFalse(model.enabled)
        XCTAssertNotNil(model.issue)
        os.cancel = false
        os.noChange = true
        let ignored = try XCTUnwrap(model.request(enable: true))
        await model.apply(ignored)
        XCTAssertNotNil(model.issue)
        XCTAssertFalse(model.enabled)
        os.noChange = false
        let stale = try XCTUnwrap(model.request(enable: true))
        os.selected = os.other
        await model.apply(stale)
        XCTAssertEqual(os.calls.count, 2)
        XCTAssertEqual(model.current, os.other)
        XCTAssertNotNil(model.issue)
        let commandLine = FolderAssociation(defaults: defaults, client: os.client(packaged: false))
        XCTAssertFalse(commandLine.available)
        XCTAssertNil(commandLine.request(enable: true))
    }

    @MainActor func testPreviousAppMissingOrFinderSpecificallyRequested() async throws {
        let os = FakeFolderClient()
        os.selected = os.other
        let model = FolderAssociation(defaults: try preferences(), client: os.client())
        let change = try XCTUnwrap(model.request(enable: true))
        await model.apply(change)
        XCTAssertEqual(model.request(enable: false, finder: true)?.target, os.finder)
        os.installed = false
        let fallback = try XCTUnwrap(model.request(enable: false))
        XCTAssertEqual(fallback.target, os.finder)
        os.cancel = true
        await model.apply(fallback)
        XCTAssertTrue(model.enabled)
        os.cancel = false
        await model.apply(fallback)
        XCTAssertEqual(model.current, os.finder)
    }

    func testOpenEventRecognizesRealFoldersBeforeExtensionsAndSkipsPackages() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        let folder = root.appendingPathComponent("中文 & files.zip", isDirectory: true)
        let app = root.appendingPathComponent("Package.app", isDirectory: true)
        let archive = root.appendingPathComponent("A.zip", isDirectory: false)
        let file = root.appendingPathComponent("file.txt", isDirectory: false)
        for path in [folder, app] { try fm.createDirectory(at: path, withIntermediateDirectories: true) }
        for path in [archive, file] { try Data().write(to: path) }
        let noSlash = URL(fileURLWithPath: folder.path, isDirectory: false)
        let result = OpenTarget.resolve([noSlash, archive, file, app, folder, URL(string: "https://example.com/a.zip")!])
        XCTAssertEqual(result, [.folder(folder.asFolder), .archive(archive.standardizedFileURL)])
        XCTAssertEqual(result.first?.container, folder.asFolder)
        XCTAssertEqual(result.last?.container.path, root.standardizedFileURL.path)
        XCTAssertNil(OpenTarget.resolve([app, file]).first?.container)
    }

    @MainActor func testOpenFolderReusesEitherPaneButDoesNotReplaceSearch() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.asFolder
        let child = root.appendingPathComponent("My Folder", isDirectory: true)
        let other = root.appendingPathComponent("Another", isDirectory: true)
        let ws = Workspace(start: root, defaults: try preferences())
        let original = ws.tab
        ws.tab.split(ws.defaults, target: child)
        ws.receive([.folder(root)])
        XCTAssertTrue(ws.pane === original.first)
        ws.receive([.folder(child)])
        XCTAssertTrue(ws.pane === original.second)
        XCTAssertEqual(ws.tabs.count, 1)
        ws.navigation.toggle(.tabs)
        ws.sidebar = false
        ws.pane.query = "a"
        defer { original.second?.disappear() }
        ws.receive([.folder(child), .folder(other), .folder(child)])
        XCTAssertEqual(ws.tabs.count, 3)
        XCTAssertEqual(ws.pane.directory, child)
        XCTAssertTrue(ws.pane !== original.second)
        XCTAssertEqual(original.second?.query, "a")
        XCTAssertTrue(ws.sidebar)
        XCTAssertFalse(ws.navigation.collapsed.contains(.tabs))
    }
}
