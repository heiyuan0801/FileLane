import AppKit
import XCTest
@testable import FileLane

final class ContextMenuTests: XCTestCase {
    @MainActor
    private func workspace() async throws -> Workspace {
        _ = NSApplication.shared
        let name = "FileLaneContext-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(name, isDirectory: true).standardizedFileURL
        let child = root.appendingPathComponent("中文 & O'Brien $PWD #1", isDirectory: true)
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
        addTeardownBlock {
            UserDefaults(suiteName: name)?.removePersistentDomain(forName: name)
            try FileManager.default.removeItem(at: root)
        }
        for file in ["outside.md", "outside.command"] {
            try Data().write(to: root.appendingPathComponent(file))
        }
        try Data().write(to: child.appendingPathComponent("inside.md"))
        let model = Workspace(start: root, defaults: defaults)
        model.pane.appear()
        try await ready(model.pane)
        return model
    }

    @MainActor
    private func ready(_ pane: Pane) async throws {
        let timeout = ContinuousClock.now + .seconds(4)
        while pane.loading && ContinuousClock.now < timeout {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertFalse(pane.loading)
        XCTAssertNil(pane.error)
    }

    @MainActor
    func testBlankAndFolderMenusOpenExactDirectory() async throws {
        let model = try await workspace()
        let pane = model.pane
        defer { pane.disappear() }
        XCTAssertEqual(pane.terminalDirectory, pane.directory)
        let blank = model.contextualMenu()
        XCTAssertNotNil(blank.item(withTitle: "新建文件夹…"))
        XCTAssertNotNil(blank.item(withTitle: "复制当前路径"))
        XCTAssertNil(blank.item(withTitle: "移到废纸篓…"))
        let folder = try XCTUnwrap(pane.items.first(where: { $0.isDirectory }))
        pane.selection = [folder.url]
        let menu = model.contextualMenu()
        let entry = try XCTUnwrap(menu.item(withTitle: "在终端中打开"))
        XCTAssertEqual(entry.toolTip, folder.url.path)
        XCTAssertEqual(entry.keyEquivalentModifierMask, [.command, .option])
        XCTAssertEqual(entry.keyEquivalent, "t")
        XCTAssertEqual(try TerminalDestination.validate(XCTUnwrap(pane.terminalDirectory)), folder.url)
        XCTAssertEqual(blank.item(withTitle: "在终端中打开")?.toolTip, pane.directory.path)
        XCTAssertNotNil(menu.item(withTitle: "打开方式")?.submenu)
    }

    @MainActor
    func testFileNeverBecomesTerminalInput() async throws {
        let model = try await workspace()
        let pane = model.pane
        defer { pane.disappear() }
        let script = try XCTUnwrap(pane.items.first(where: { $0.name == "outside.command" }))
        pane.selection = [script.url]
        XCTAssertEqual(pane.terminalDirectory, pane.directory)
        XCTAssertThrowsError(try TerminalDestination.validate(script.url))
        XCTAssertThrowsError(try TerminalDestination.validate(pane.directory.appendingPathComponent("missing")))
        XCTAssertThrowsError(try TerminalDestination.validate(XCTUnwrap(URL(string: "https://example.org/"))))
        let menu = model.contextualMenu()
        XCTAssertEqual(menu.item(withTitle: "在终端中打开")?.toolTip, pane.directory.path)
        XCTAssertNotNil(menu.item(withTitle: "复制名称"))
        XCTAssertNotNil(menu.item(withTitle: "制作副本"))
        pane.selection = Set(pane.items.filter { !$0.isDirectory }.map(\.url))
        XCTAssertEqual(pane.terminalDirectory, pane.directory)
        XCTAssertNil(model.contextualMenu().item(withTitle: "打开方式"))
    }

    @MainActor
    func testSearchSelectionUsesParentAndAvoidsAmbiguousDestinations() async throws {
        let model = try await workspace()
        let pane = model.pane
        defer { pane.disappear() }
        pane.scope = .descendants
        pane.query = "ext:md"
        try await ready(pane)
        let inside = try XCTUnwrap(pane.items.first { $0.name == "inside.md" })
        pane.selection = [inside.url]
        XCTAssertEqual(pane.terminalDirectory, inside.url.deletingLastPathComponent())
        XCTAssertNotNil(model.contextualMenu().item(withTitle: "打开所在文件夹"))
        pane.selection = Set(pane.items.map(\.url))
        XCTAssertNil(pane.terminalDirectory)
        XCTAssertNil(model.contextualMenu().item(withTitle: "在终端中打开"))
        pane.scope = .mac
        XCTAssertTrue(pane.selection.isEmpty)
        XCTAssertNil(pane.terminalDirectory)
        let menu = model.contextualMenu()
        XCTAssertNil(menu.item(withTitle: "在终端中打开"))
        XCTAssertNil(menu.item(withTitle: "新建文件夹…"))
    }

    @MainActor
    func testMenuUsesActivePaneInSplitMode() async throws {
        let model = try await workspace()
        let left = model.pane
        let folder = try XCTUnwrap(left.items.first { $0.isDirectory })
        model.tab.split(model.defaults, target: folder.url)
        let right = model.pane
        right.appear()
        defer { right.disappear(); left.disappear() }
        try await ready(right)
        XCTAssertEqual(model.contextualMenu().item(withTitle: "在终端中打开")?.toolTip, folder.url.path)
        model.tab.focus(left)
        XCTAssertEqual(model.contextualMenu().item(withTitle: "在终端中打开")?.toolTip, left.directory.path)
    }
}
