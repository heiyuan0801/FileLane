import Foundation
import XCTest
@testable import FileLane
import FileLaneCore

final class BrowserTests: XCTestCase {
    private struct Fixture {
        let root: URL
        let child: URL
        let defaults: UserDefaults
    }

    private func fixture() throws -> Fixture {
        let id = "FileLaneTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(id, isDirectory: true)
            .standardizedFileURL
        let child = root.appendingPathComponent("子目录", isDirectory: true)
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
        addTeardownBlock {
            UserDefaults(suiteName: id)?.removePersistentDomain(forName: id)
            try FileManager.default.removeItem(at: root)
        }
        try Data("abc".utf8).write(to: root.appendingPathComponent("alpha.md"))
        try Data("longer".utf8).write(to: root.appendingPathComponent("archive.txt"))
        try Data().write(to: root.appendingPathComponent(".hidden"))
        try Data().write(to: child.appendingPathComponent("needle.log"))
        return Fixture(root: root, child: child, defaults: defaults)
    }

    @MainActor
    private func waitUntil(_ description: String, file: StaticString = #filePath, line: UInt = #line,
                           _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() {
            guard ContinuousClock.now < deadline else {
                XCTFail("Timed out waiting for \(description)", file: file, line: line)
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    @MainActor
    private func loaded(_ pane: Pane, file: StaticString = #filePath, line: UInt = #line) async throws {
        try await waitUntil("load of \(pane.directory.path)", file: file, line: line) { !pane.loading }
        XCTAssertNil(pane.error, file: file, line: line)
    }

    @MainActor
    func testHistoryAndUpReselectsChild() async throws {
        let f = try fixture()
        let pane = Pane(f.root, defaults: f.defaults)
        pane.appear()
        defer { pane.disappear() }
        try await loaded(pane)
        XCTAssertEqual(Set(pane.items.map(\.name)), ["子目录", "alpha.md", "archive.txt"])
        pane.go(f.child)
        try await loaded(pane)
        XCTAssertEqual(pane.items.map(\.name), ["needle.log"])
        XCTAssertEqual(pane.backStack.map(\.path), [f.root.path])
        pane.up()
        try await loaded(pane)
        XCTAssertEqual(pane.directory.path, f.root.path)
        XCTAssertEqual(pane.paths.map(\.path), [f.child.path])
        pane.back()
        try await loaded(pane)
        XCTAssertEqual(pane.directory.path, f.child.path)
        XCTAssertTrue(pane.selection.isEmpty)
        XCTAssertEqual(pane.forwardStack.map(\.path), [f.root.path])
        pane.forward()
        try await loaded(pane)
        XCTAssertEqual(pane.directory.path, f.root.path)
        XCTAssertTrue(pane.forwardStack.isEmpty)
        pane.back()
        pane.back()
        pane.go(f.child)
        try await loaded(pane)
        XCTAssertTrue(pane.forwardStack.isEmpty)
        XCTAssertEqual(pane.backStack.map(\.path), [f.root.path])
    }

    @MainActor
    func testLatestSearchWinsAndNavigationCancelsPendingResults() async throws {
        let f = try fixture()
        let pane = Pane(f.root, defaults: f.defaults)
        pane.appear()
        defer { pane.disappear() }
        try await loaded(pane)
        pane.query = "alpha"
        await Task.yield()
        pane.query = "archive"
        XCTAssertTrue(pane.loading)
        XCTAssertTrue(pane.items.isEmpty)
        let version = pane.version
        try await loaded(pane)
        XCTAssertEqual(pane.version, version + 1)
        XCTAssertEqual(pane.items.map(\.name), ["archive.txt"])

        pane.query = "needle"
        try await loaded(pane)
        XCTAssertTrue(pane.items.isEmpty)
        pane.scope = .descendants
        try await loaded(pane)
        XCTAssertEqual(pane.items.map(\.name), ["needle.log"])

        pane.query = "alpha"
        await Task.yield()
        pane.go(f.child)
        try await loaded(pane)
        let enteredVersion = pane.version
        // Wait past the old search's debounce interval to catch a stale completion.
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertEqual(pane.version, enteredVersion)
        XCTAssertEqual(pane.query, "")
        XCTAssertEqual(pane.items.map(\.name), ["needle.log"])
    }

    @MainActor
    func testViewAndSortPreferencesArePerDirectory() async throws {
        let f = try fixture()
        let pane = Pane(f.root, defaults: f.defaults)
        pane.appear()
        defer { pane.disappear() }
        try await loaded(pane)
        pane.setLayout(.icons)
        pane.order(.size)
        try await loaded(pane)
        XCTAssertFalse(pane.ascending)
        XCTAssertEqual(pane.items.map(\.name), ["子目录", "archive.txt", "alpha.md"])
        pane.order(.size)
        try await loaded(pane)
        XCTAssertTrue(pane.ascending)
        XCTAssertEqual(pane.items.map(\.name), ["子目录", "alpha.md", "archive.txt"])
        pane.go(f.child)
        try await loaded(pane)
        XCTAssertEqual(pane.layout, .details)
        XCTAssertEqual(pane.sort, .name)
        pane.setLayout(.photos)
        pane.back()
        try await loaded(pane)
        XCTAssertEqual(pane.layout, .icons)
        XCTAssertEqual(pane.sort, .size)
        XCTAssertTrue(pane.ascending)
        XCTAssertEqual(Pane(f.child, defaults: f.defaults).layout, .photos)
    }

    @MainActor
    func testTabsKeepIndependentPanesAndCollapseRetainsActiveSide() async throws {
        let f = try fixture()
        let workspace = Workspace(start: f.root, defaults: f.defaults)
        let original = workspace.tab
        let left = original.first
        left.appear()
        defer { left.disappear() }
        try await loaded(left)
        left.selection = [try XCTUnwrap(left.items.first { $0.name == "alpha.md" }?.url)]
        let previousSelection = left.selection

        original.split(f.defaults, target: f.child)
        let right = try XCTUnwrap(original.second)
        right.appear()
        defer { right.disappear() }
        try await loaded(right)
        XCTAssertTrue(workspace.pane === right)
        XCTAssertTrue(original.opposite === left)
        XCTAssertTrue(right.selection.isEmpty)
        right.up()
        try await loaded(right)
        XCTAssertEqual(right.backStack.map(\.path), [f.child.path])
        XCTAssertTrue(left.backStack.isEmpty)
        XCTAssertEqual(left.selection, previousSelection)
        XCTAssertNotEqual(right.selection, left.selection)

        original.focus(left)
        workspace.newTab(f.child)
        let other = workspace.tab
        XCTAssertEqual(workspace.tabs.count, 2)
        XCTAssertTrue(other !== original)
        XCTAssertNil(other.second)
        XCTAssertEqual(workspace.pane.directory.path, f.child.path)
        workspace.cycle(-1)
        XCTAssertTrue(workspace.pane === left)
        XCTAssertEqual(workspace.pane.selection, previousSelection)
        workspace.cycle(1)
        workspace.close(other)
        XCTAssertTrue(workspace.tab === original)
        original.focus(right)
        original.comparing = true
        original.split(f.defaults)
        XCTAssertTrue(original.first === right)
        XCTAssertTrue(original.active === right)
        XCTAssertNil(original.opposite)
        XCTAssertFalse(original.comparing)
    }

    @MainActor
    func testDirectoryMonitorRefreshesFilesAndPrunesSelection() async throws {
        let f = try fixture()
        let pane = Pane(f.child, defaults: f.defaults)
        pane.appear()
        defer { pane.disappear() }
        try await loaded(pane)
        let added = f.child.appendingPathComponent("new.txt")
        try Data().write(to: added)
        try await waitUntil("new file in monitored folder") {
            pane.items.contains { $0.url.path == added.path }
        }
        pane.selection = [try XCTUnwrap(pane.items.first { $0.url.path == added.path }?.url)]
        try FileManager.default.removeItem(at: added)
        try await waitUntil("deleted file to leave the listing") {
            pane.items.map(\.name) == ["needle.log"]
        }
        XCTAssertTrue(pane.selection.isEmpty)
        XCTAssertNil(pane.error)
    }

    @MainActor
    func testUnavailableDirectoryClearsOldRowsAndBackRecovers() async throws {
        let f = try fixture()
        let pane = Pane(f.child, defaults: f.defaults)
        pane.appear()
        defer { pane.disappear() }
        try await loaded(pane)
        pane.selection = [try XCTUnwrap(pane.items.first?.url)]
        pane.go(f.root.appendingPathComponent("missing", isDirectory: true))
        try await waitUntil("directory error") { !pane.loading }
        XCTAssertNotNil(pane.error)
        XCTAssertTrue(pane.items.isEmpty)
        XCTAssertTrue(pane.selection.isEmpty)
        pane.back()
        try await loaded(pane)
        XCTAssertEqual(pane.items.map(\.name), ["needle.log"])
    }

    @MainActor
    func testPhotosFilterClearsInvisibleSelectionAndHonorsHiddenFlag() async throws {
        let f = try fixture()
        try Data().write(to: f.root.appendingPathComponent("cover.png"))
        try Data().write(to: f.root.appendingPathComponent(".private.jpg"))
        let p = Pane(f.root, defaults: f.defaults)
        p.appear()
        defer { p.disappear() }
        try await loaded(p)
        p.selection = Set(p.items.map(\.url))
        p.setLayout(.photos)
        try await loaded(p)
        XCTAssertTrue(p.paths.isEmpty)
        XCTAssertEqual(p.items.map(\.name), ["cover.png"])
        p.hidden = true
        try await loaded(p)
        XCTAssertEqual(Set(p.items.map(\.name)), ["cover.png", ".private.jpg"])
        p.setLayout(.details)
        try await loaded(p)
        XCTAssertEqual(p.items.count, 6)
    }

    @MainActor
    func testShelfCopyAndMoveAcrossVisiblePanes() async throws {
        let f = try fixture()
        let workspace = Workspace(start: f.root, defaults: f.defaults)
        let left = workspace.pane
        workspace.tab.split(f.defaults, target: f.child)
        let right = workspace.pane
        left.appear()
        right.appear()
        defer { left.disappear(); right.disappear() }
        try await loaded(left)
        try await loaded(right)
        workspace.tab.focus(left)
        let file = try XCTUnwrap(left.items.first { $0.name == "alpha.md" }?.url)
        left.selection = [file]
        workspace.collect()
        workspace.collect()
        XCTAssertEqual(workspace.shelf, [file])
        workspace.transfer(workspace.shelf, to: right, move: false)
        try await waitUntil("copy") { workspace.busy == nil }
        try await loaded(right)
        XCTAssertEqual(right.paths.map(\.lastPathComponent), ["alpha.md"])
        XCTAssertEqual(try Data(contentsOf: f.child.appendingPathComponent("alpha.md")), try Data(contentsOf: file))
        let txt = try XCTUnwrap(left.items.first { $0.name == "archive.txt" }?.url)
        workspace.transfer([txt], to: right, move: true)
        try await waitUntil("move") { workspace.busy == nil }
        try await loaded(right)
        try await loaded(left)
        XCTAssertFalse(left.items.contains { $0.name == "archive.txt" })
        XCTAssertEqual(right.paths.map(\.lastPathComponent), ["archive.txt"])
        XCTAssertEqual(try Data(contentsOf: f.child.appendingPathComponent("archive.txt")), Data("longer".utf8))
    }

    @MainActor func testLegacyDirectoryPreferencesUpgradeAndKeepLayout() async throws {
        let f = try fixture()
        let legacy: [String: Any] = ["layout": "图标", "sort": "modified", "ascending": false, "stamp": 1234.0]
        f.defaults.set(try JSONSerialization.data(withJSONObject: [f.root.path: legacy]), forKey: "views")
        let pane = Pane(f.root, defaults: f.defaults)
        XCTAssertEqual(pane.layout, .icons)
        XCTAssertEqual(pane.sort, .modified)
        XCTAssertFalse(pane.ascending)
        XCTAssertTrue(pane.foldersFirst)
        pane.toggleFoldersFirst()
        pane.order(.created)
        let restored = Pane(f.root, defaults: f.defaults)
        XCTAssertEqual(restored.layout, .icons)
        XCTAssertEqual(restored.sort, .created)
        XCTAssertFalse(restored.ascending)
        XCTAssertFalse(restored.foldersFirst)
        XCTAssertTrue(Pane(f.child, defaults: f.defaults).foldersFirst)
    }

    @MainActor func testRapidReorderingKeepsSelectionAndLatestSearchWithoutNewScan() async throws {
        let f = try fixture()
        let pane = Pane(f.root, defaults: f.defaults)
        pane.appear()
        defer { pane.disappear() }
        try await loaded(pane)
        let original = try XCTUnwrap(pane.items.first { $0.name == "alpha.md" })
        pane.selection = [original.url]
        let version = pane.version
        pane.order(.size)
        pane.order(.accessed)
        pane.order(.created)
        pane.toggleFoldersFirst()
        pane.order(.size)
        try await loaded(pane)
        XCTAssertEqual(pane.version, version + 1)
        XCTAssertEqual(pane.items.map(\.name), ["archive.txt", "alpha.md", "子目录"])
        XCTAssertEqual(pane.selected, [original])
        pane.query = "type:file"
        pane.order(.modified)
        pane.order(.fileExtension)
        pane.setAscending(false)
        try await loaded(pane)
        XCTAssertEqual(pane.sort, .fileExtension)
        XCTAssertFalse(pane.ascending)
        XCTAssertEqual(pane.items.map(\.name), ["archive.txt", "alpha.md"])
        XCTAssertTrue(pane.selection.isEmpty)
    }

    @MainActor func testSortDoesNotRereadDiskAndKeepsHiddenState() async throws {
        let f = try fixture()
        let pane = Pane(f.root, defaults: f.defaults)
        pane.appear()
        try await loaded(pane)
        pane.disappear()
        defer { pane.disappear() }
        try Data("changed".utf8).write(to: f.root.appendingPathComponent("added.txt"))
        pane.order(.size)
        try await loaded(pane)
        XCTAssertEqual(pane.items.map(\.name), ["子目录", "archive.txt", "alpha.md"])
        pane.appear()
        try await loaded(pane)
        XCTAssertEqual(pane.items.map(\.name), ["子目录", "added.txt", "archive.txt", "alpha.md"])
        XCTAssertFalse(pane.hidden)
    }


    @MainActor func testOverlappingViewsDoNotStopFolderMonitoringOrSorting() async throws {
        let f = try fixture()
        let pane = Pane(f.root, defaults: f.defaults)
        let before = UUID(), after = UUID()
        pane.appear(observer: before)
        defer { pane.disappear(observer: after) }
        try await loaded(pane)
        pane.order(.size)
        try await loaded(pane)
        pane.appear(observer: after)
        pane.disappear(observer: before)
        pane.resetOrder()
        try await loaded(pane)
        XCTAssertEqual(pane.items.map(\.name), ["子目录", "alpha.md", "archive.txt"])
        let added = f.root.appendingPathComponent("added.txt")
        try Data().write(to: added)
        try await waitUntil("file after language change") { pane.items.contains { $0.url == added } }
        XCTAssertEqual(pane.items.map(\.name), ["子目录", "added.txt", "alpha.md", "archive.txt"])
    }

    @MainActor func testDefaultsFollowChangesUnlessFolderHasCustomSort() async throws {
        let f = try fixture()
        let model = Workspace(start: f.root, defaults: f.defaults)
        let pane = model.pane
        pane.appear()
        defer { pane.disappear() }
        try await loaded(pane)
        pane.setLayout(.icons)
        let size = FileOrder(key: .size, ascending: false, foldersFirst: false)
        model.defaultOrder = size
        try await loaded(pane)
        XCTAssertEqual(pane.items.map(\.name), ["archive.txt", "alpha.md", "子目录"])
        let again = Pane(f.root, defaults: f.defaults)
        XCTAssertEqual(again.layout, .icons)
        XCTAssertEqual(again.ordering, size)
        XCTAssertTrue(again.usesDefaultOrder)
        pane.order(.created)
        try await loaded(pane)
        model.defaultOrder = FileOrder()
        XCTAssertEqual(pane.sort, .created)
        XCTAssertEqual(Pane(f.root, defaults: f.defaults).sort, .created)
        XCTAssertEqual(Pane(f.child, defaults: f.defaults).sort, .name)
        pane.resetOrder()
        try await loaded(pane)
        XCTAssertEqual(pane.ordering, FileOrder())
        XCTAssertEqual(pane.items.map(\.name), ["子目录", "alpha.md", "archive.txt"])
        XCTAssertTrue(Pane(f.root, defaults: f.defaults).usesDefaultOrder)
    }

}
