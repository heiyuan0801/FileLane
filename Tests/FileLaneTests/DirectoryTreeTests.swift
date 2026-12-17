import Foundation
import XCTest
@testable import FileLane

final class DirectoryTreeTests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true).asFolder
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
    }
    override func tearDownWithError() throws { try fm.removeItem(at: root) }

    @discardableResult private func folder(_ name: String) throws -> URL {
        let url = root.appendingPathComponent(name, isDirectory: true)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @MainActor private func wait(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        let end = ContinuousClock.now + .seconds(4)
        while !condition() && ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition(), file: file, line: line)
    }

    func testFolderReaderListsOnlyOneLevelAndDoesNotFollowLinksOrPackages() throws {
        let ten = try folder("Folder 10")
        let two = try folder("Folder 2")
        let hidden = try folder(".hidden")
        try folder("Folder 2/Inside")
        try folder("Sample.app/Contents")
        try Data("text".utf8).write(to: root.appendingPathComponent("file.txt"))
        try fm.createSymbolicLink(at: root.appendingPathComponent("cycle"), withDestinationURL: root)
        XCTAssertEqual(try FolderChildren.read(root, hidden: false), [two, ten])
        XCTAssertEqual(Set(try FolderChildren.read(root, hidden: true)), [two, ten, hidden])
    }

    @MainActor func testExpandingOneCopyDoesNotExpandAnotherOrLoadGrandchildren() async throws {
        let a = try folder("A")
        let b = try folder("B")
        let inner = try folder("A/Inner")
        let tree = DirectoryTree()
        let pin = FolderNode(.favorites, root)
        let disk = FolderNode(.volumes, root)
        XCTAssertEqual(tree.visible(pin), [pin])
        tree.toggle(pin)
        try await wait { tree.status(pin) == nil }
        XCTAssertEqual(tree.visible(pin).map(\.url), [root, a, b])
        XCTAssertEqual(tree.visible(disk), [disk])
        tree.expand(pin.child(a))
        try await wait { tree.visible(pin).count == 4 }
        XCTAssertEqual(tree.visible(pin).map(\.url), [root, a, inner, b])
        XCTAssertEqual(tree.visible(pin).map(\.depth), [0, 1, 2, 1])
        tree.expand(disk)
        tree.collapse(pin)
        XCTAssertFalse(tree.expanded(pin.child(a)))
        XCTAssertTrue(tree.expanded(disk))
        tree.removeMissingRoots([], from: .volumes)
        XCTAssertFalse(tree.expanded(disk))
    }

    @MainActor func testRevealTakesNearestRootAndChecksComponentBoundaries() async throws {
        let ancestor = try folder("Team")
        let sibling = try folder("Teamwork")
        let deep = try folder("Team/项目 2/原型")
        let disk = FolderNode(.volumes, root)
        let pin = FolderNode(.favorites, ancestor)
        XCTAssertEqual(DirectoryTree.bestRoot(for: deep, in: [disk, pin]), pin)
        XCTAssertEqual(DirectoryTree.bestRoot(for: sibling, in: [pin, disk]), disk)
        XCTAssertNil(DirectoryTree.bestRoot(for: sibling, in: [pin]))
        let tree = DirectoryTree()
        let result = await tree.reveal(deep, from: pin)
        XCTAssertEqual(result?.url, deep)
        XCTAssertEqual(result?.depth, 2)
        XCTAssertFalse(tree.expanded(try XCTUnwrap(result)))
        XCTAssertEqual(tree.visible(pin).count, 3)
        XCTAssertFalse(tree.expanded(disk))
    }

    @MainActor func testVisibilityAndMissingChildrenPruneExpandedSubtrees() async throws {
        let secret = try folder(".internal")
        let nested = try folder(".internal/logs")
        let rootNode = FolderNode(.favorites, root)
        let tree = DirectoryTree(hidden: true)
        let result = await tree.reveal(nested, from: rootNode)
        XCTAssertEqual(result?.url, nested)
        tree.reload(hidden: false)
        try await wait { tree.status(rootNode) == .empty }
        XCTAssertFalse(tree.expanded(rootNode.child(secret)))
        tree.reload(hidden: true)
        try await wait { tree.visible(rootNode).count == 2 }
        XCTAssertEqual(tree.visible(rootNode).last?.url, secret)
    }

    @MainActor func testRevealDoesNotWaitForFilesystemNotificationAfterCreation() async throws {
        let pin = FolderNode(.favorites, root)
        let tree = DirectoryTree()
        tree.expand(pin)
        try await wait { tree.status(pin) == .empty }
        let fresh = try folder("New/Nested")
        let found = await tree.reveal(fresh, from: pin)
        XCTAssertEqual(found?.url, fresh)
        XCTAssertEqual(tree.visible(pin).last?.url, fresh)
        let secret = try folder(".private")
        let hidden = await tree.reveal(secret, from: pin)
        XCTAssertNil(hidden)
        XCTAssertFalse(tree.expanded(pin.child(secret)))
    }

    @MainActor func testFailedBranchCanRetryAndLiveChangesUpdateOnlyTheExpandedParent() async throws {
        let missing = root.appendingPathComponent("Missing", isDirectory: true)
        let node = FolderNode(.favorites, missing)
        let tree = DirectoryTree()
        tree.expand(node)
        try await wait { tree.status(node) == .failed }
        try folder("Missing")
        tree.refresh(node)
        try await wait { tree.status(node) == .empty }
        let live = try folder("Missing/Live")
        try await wait { tree.visible(node).last?.url == live }
        tree.expand(node.child(live))
        try await wait { tree.status(node.child(live)) == .empty }
        try fm.removeItem(at: live)
        try await wait { tree.status(node) == .empty }
        XCTAssertFalse(tree.expanded(node.child(live)))
    }

    @MainActor func testCollapsedBranchIgnoresResultsFromAnOldScan() async throws {
        let a = try folder("A")
        let gate = DispatchSemaphore(value: 0)
        let started = expectation(description: "reading")
        let finished = expectation(description: "scan finished")
        let tree = DirectoryTree(read: { _, _ in
            started.fulfill()
            _ = gate.wait(timeout: .now() + 3)
            finished.fulfill()
            return [a]
        })
        let pin = FolderNode(.favorites, root)
        tree.expand(pin)
        await fulfillment(of: [started], timeout: 2)
        tree.collapse(pin)
        gate.signal()
        await fulfillment(of: [finished], timeout: 2)
        XCTAssertEqual(tree.visible(pin), [pin])
        XCTAssertFalse(tree.expanded(pin))
    }

    @MainActor func testHiddenSectionsPauseMonitoringAndReopenWithFreshContents() async throws {
        let suite = "FileLaneTree.\(UUID().uuidString)"
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite) }
        let navigation = SidebarModel(defaults: prefs)
        let tree = navigation.tree
        let pin = FolderNode(.favorites, root)
        let disk = FolderNode(.volumes, root)
        tree.expand(pin)
        tree.expand(disk)
        try await wait { tree.status(pin) == .empty && tree.status(disk) == .empty }
        navigation.toggle(.favorites)
        let a = try folder("Created while the favorites were hidden")
        try await wait { tree.visible(disk).last?.url == a }
        XCTAssertTrue(tree.expanded(pin))
        XCTAssertEqual(tree.status(pin), .empty)
        navigation.isVisible = false
        navigation.show(.favorites)
        try folder("Another")
        navigation.isVisible = true
        try await wait { tree.visible(pin).count == 3 && tree.visible(disk).count == 3 }
        tree.expand(pin.child(a))
        tree.collapseAll(in: .favorites)
        XCTAssertFalse(tree.hasExpandedFolders(in: .favorites))
        XCTAssertEqual(tree.visible(pin), [pin])
        XCTAssertTrue(tree.hasExpandedFolders(in: .volumes))
        XCTAssertEqual(tree.visible(disk).count, 3)
    }
}
