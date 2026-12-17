import AppKit
import XCTest
import FileLaneCore
@testable import FileLane

final class ArchiveBrowserTests: XCTestCase {
    @MainActor private func ready(_ browser: ArchiveBrowser) async throws {
        let timeout = ContinuousClock.now + .seconds(5)
        while (browser.loading || browser.job.running || browser.workspace.archiveJob.running || browser.workspace.pane.loading)
                && ContinuousClock.now < timeout {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertFalse(browser.loading || browser.job.running || browser.workspace.archiveJob.running)
        XCTAssertNil(browser.error)
    }

    @MainActor private func setupBrowser() async throws -> ArchiveBrowser {
        _ = NSApplication.shared
        let id = "FileLaneArchives-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(id, isDirectory: true).standardizedFileURL
        let folder = root.appendingPathComponent("Photos", isDirectory: true)
        let text = root.appendingPathComponent("Readme.md")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock {
            UserDefaults(suiteName: id)?.removePersistentDomain(forName: id)
            try FileManager.default.removeItem(at: root)
        }
        try Data("# Hello".utf8).write(to: text)
        try Data("示例".utf8).write(to: folder.appendingPathComponent("demo.txt"))
        try Data("test".utf8).write(to: folder.appendingPathComponent("more.txt"))
        let zip = try Archives.compress([folder, text])
        let model = Workspace(start: root, defaults: defaults)
        model.pane.appear()
        let browser = ArchiveBrowser(workspace: model, url: zip)
        browser.reload()
        try await ready(browser)
        return browser
    }

    @MainActor func testRightClickFileFolderArchiveAndMultipleSelection() async throws {
        let browser = try await setupBrowser()
        let model = browser.workspace
        let pane = model.pane
        defer { pane.disappear(); browser.close() }
        XCTAssertNil(model.contextualMenu().item(withTitle: "压缩为 ZIP"))
        for item in pane.items {
            pane.selection = [item.url]
            let menu = model.contextualMenu()
            XCTAssertNotNil(menu.item(withTitle: "压缩为 ZIP"))
            let choices = try XCTUnwrap(menu.item(withTitle: "更多压缩选项")?.submenu)
            for title in ["压缩为 7Z", "压缩为 TAR", "压缩为 TAR.GZ", "压缩到…"] {
                XCTAssertNotNil(choices.item(withTitle: title))
            }
            for title in ["浏览压缩包", "解压到同名文件夹", "解压到此处", "解压到…"] {
                XCTAssertEqual(menu.item(withTitle: title) != nil, item.url == browser.url)
            }
        }
        pane.selection = Set(pane.items.map(\.url))
        XCTAssertNotNil(model.contextualMenu().item(withTitle: "压缩为 ZIP"))
        XCTAssertNil(model.contextualMenu().item(withTitle: "分别解压到同名文件夹"))
        model.compress([browser.url], format: .tar)
        try await ready(browser)
        pane.selection = Set(pane.items.filter(\.isArchive).map(\.url))
        XCTAssertEqual(pane.selection.count, 2)
        XCTAssertNotNil(model.contextualMenu().item(withTitle: "分别解压到同名文件夹"))
    }

    @MainActor func testArchiveNavigationSelectionFilterAndSearch() async throws {
        let browser = try await setupBrowser()
        defer { browser.workspace.pane.disappear(); browser.close() }
        XCTAssertEqual(browser.items.map(\.name), ["Photos", "Readme.md"])
        let photos = try XCTUnwrap(browser.items.first)
        browser.openRow(photos)
        try await ready(browser)
        XCTAssertEqual(browser.items.map(\.name), ["demo.txt", "more.txt"])
        browser.order(.name)
        try await ready(browser)
        XCTAssertEqual(browser.items.map(\.name), ["more.txt", "demo.txt"])
        browser.up()
        try await ready(browser)
        XCTAssertEqual(browser.selection, [photos.url])
        browser.back()
        try await ready(browser)
        XCTAssertEqual(browser.folder, "Photos")
        browser.forward()
        try await ready(browser)
        XCTAssertEqual(browser.folder, "")
        browser.query = "not present"
        browser.query = "ext:txt"
        try await ready(browser)
        XCTAssertEqual(browser.items.count, 2)
        XCTAssertTrue(browser.items.allSatisfy { !$0.url.isFileURL })
        browser.selection = Set(browser.items.map(\.url))
        XCTAssertTrue(browser.canPreview)
        let menu = browser.menu()
        XCTAssertNotNil(menu.item(withTitle: "提取所选项目…"))
        XCTAssertNotNil(menu.item(withTitle: "快速查看"))
        XCTAssertNil(menu.item(withTitle: "移到废纸篓…"))
        XCTAssertNil(menu.item(withTitle: "剪切"))
        XCTAssertTrue(browser.workspace.pane.selection.isEmpty)
    }

    @MainActor func testSelectionExtractsOnlyCurrentFolderFileAndLeavesContainerUnchanged() async throws {
        let browser = try await setupBrowser()
        defer { browser.workspace.pane.disappear(); browser.close() }
        let compressed = try Data(contentsOf: browser.url)
        browser.go("Photos")
        try await ready(browser)
        browser.selection = [try XCTUnwrap(browser.items.first).url]
        browser.extract(selectedOnly: true, choose: false)
        try await ready(browser)
        XCTAssertEqual(browser.written.map(\.lastPathComponent), ["demo.txt"])
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(browser.written.first)), Data("示例".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: browser.beside.appendingPathComponent("more.txt").path))
        XCTAssertEqual(try Data(contentsOf: browser.url), compressed)
    }

    @MainActor func testNoExternalLoadsInMarkdownPreview() throws {
        let source = "# 目录\n\n- **文件**\n> 注释\n```\nprint(123)\n```\n[example](https://example.org/)"
        let doc = try XCTUnwrap(MarkdownDocument(source))
        XCTAssertEqual(doc.blocks.map(\.style), [.header(1), .body, .bullet, .quote, .code, .body])
        let rendered = doc.styled()
        XCTAssertTrue(rendered.string.contains("•  文件"))
        XCTAssertFalse(rendered.string.contains("**"))
        XCTAssertEqual(try XCTUnwrap(rendered.attribute(.font, at: 0, effectiveRange: nil) as? NSFont).pointSize, 28)
        rendered.enumerateAttributes(in: NSRange(location: 0, length: rendered.length)) { attrs, _, _ in
            XCTAssertNil(attrs[.link])
            XCTAssertNil(attrs[.attachment])
        }
        XCTAssertNil(MarkdownDocument(String(repeating: "A", count: 256 * 1024 + 1)))
    }

    @MainActor func testViewingHiddenArchiveMembersDoesNotChangeWorkspace() async throws {
        let browser = try await setupBrowser()
        defer { browser.workspace.pane.disappear(); browser.close() }
        let original = browser.workspace.pane.hidden
        browser.toggleHidden()
        try await ready(browser)
        XCTAssertNotEqual(browser.showHidden, original)
        XCTAssertEqual(browser.workspace.pane.hidden, original)
    }

    @MainActor func testJobCancellationAndImmediateReuse() async throws {
        let job = ArchiveJob()
        let name = FileManager.default.temporaryDirectory
        var cancelled = false
        var result = 0
        job.start("取消测试", file: name) { _, _ -> Int in
            for _ in 0..<100 {
                try Task.checkCancellation()
                Thread.sleep(forTimeInterval: 0.005)
            }
            return 1
        } success: { _, _ in
            XCTFail("Cancelled job completed")
        } failure: { cancelled = $0 is CancellationError }
        job.cancel()
        let deadline = ContinuousClock.now + .seconds(3)
        while job.running && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(cancelled)
        XCTAssertNil(job.progress)
        XCTAssertFalse(job.cancelling)
        job.start("重试", file: name) { _, _ in 42 } success: { value, _ in
            result = value
        } failure: { _ in XCTFail("Second job failed") }
        while job.running && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(result, 42)
        XCTAssertFalse(job.running)
        XCTAssertNil(job.progress)
    }

    @MainActor func testArchiveSortCommandsUseAvailableMetadataAndRetainSelection() async throws {
        let browser = try await setupBrowser()
        defer { browser.workspace.pane.disappear(); browser.close() }
        let sort = try XCTUnwrap(browser.menu().item(withTitle: tr("排序方式"))?.submenu)
        XCTAssertNil(sort.item(withTitle: SortKey.accessed.title))
        XCTAssertNil(sort.item(withTitle: SortKey.created.title))
        XCTAssertNotNil(sort.item(withTitle: SortKey.fileExtension.title))
        let readme = try XCTUnwrap(browser.items.first { $0.name == "Readme.md" })
        browser.selection = [readme.url]
        browser.order(.created)
        XCTAssertEqual(browser.sort, .name)
        browser.toggleFoldersFirst()
        browser.order(.size)
        try await ready(browser)
        XCTAssertEqual(browser.items.map(\.name), ["Readme.md", "Photos"])
        XCTAssertEqual(browser.selected.map(\.name), ["Readme.md"])
        browser.order(.fileExtension)
        try await ready(browser)
        XCTAssertTrue(browser.ascending)
        XCTAssertEqual(browser.items.map(\.name), ["Photos", "Readme.md"])
        XCTAssertEqual(browser.selection, [readme.url])
        XCTAssertTrue(browser.workspace.pane.foldersFirst)
    }

}
