import Foundation
import XCTest
@testable import FileLaneCore

final class FileOperationsTests: XCTestCase {
    private typealias Ops = FileOperations
    private var root: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent("FileLane-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        try fm.removeItem(at: root)
    }

    private func file(_ name: String, in parent: URL? = nil) throws -> URL {
        let url = try Ops.createFile(in: parent ?? root, name: name)
        try Data(name.utf8).write(to: url)
        return url
    }

    private func contents(_ url: URL) throws -> String {
        try String(contentsOf: url, encoding: .utf8)
    }

    func testCreationDoesNotReplaceExistingItemsOrEscapeParent() throws {
        let folder = try Ops.createFolder(in: root, name: "收件箱")
        let source = try file("草稿.txt", in: folder)
        XCTAssertTrue(folder.hasDirectoryPath)
        XCTAssertThrowsError(try Ops.createFolder(in: root, name: "收件箱"))
        XCTAssertThrowsError(try Ops.createFile(in: folder, name: "草稿.txt"))
        XCTAssertThrowsError(try Ops.createFolder(in: folder, name: "草稿.txt"))
        for name in ["", " ", ".", "..", "../escape", "../\u{0301}escape", "/absolute", "a/b", "a\0b"] {
            XCTAssertThrowsError(try Ops.createFile(in: folder, name: name))
            XCTAssertThrowsError(try Ops.createFolder(in: folder, name: name))
            XCTAssertThrowsError(try Ops.rename(source, to: name))
        }
        XCTAssertEqual(try contents(source), "草稿.txt")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: root.path), ["收件箱"])
    }

    func testSameParentCopyNumbersBeforeExtensionAndMoveIsNoOp() throws {
        let url = try file("photo.tiff")
        let existing = try file("photo 2.tiff")
        let copied = try XCTUnwrap(Ops.transfer([url], to: root, move: false).first)
        XCTAssertEqual(copied.lastPathComponent, "photo 3.tiff")
        XCTAssertEqual(try contents(copied), "photo.tiff")
        XCTAssertEqual(try contents(existing), "photo 2.tiff")
        XCTAssertEqual(try Ops.transfer([url], to: root, move: true), [url])
        XCTAssertEqual(try contents(url), "photo.tiff")
    }

    func testConflictingMovesAreRejectedBeforeFirstMutation() throws {
        let folder = try Ops.createFolder(in: root, name: "archive")
        let first = try file("first")
        let second = try file("second")
        let conflict = try file("second", in: folder)
        XCTAssertThrowsError(try Ops.transfer([first, second], to: folder, move: true))
        XCTAssertEqual(try contents(first), "first")
        XCTAssertEqual(try contents(conflict), "second")
        let moved = try XCTUnwrap(Ops.transfer([first], to: folder, move: true).first)
        XCTAssertFalse(fm.fileExists(atPath: first.path))
        XCTAssertEqual(try contents(moved), "first")
    }

    func testMultipleSourceParentsWithSameBasename() throws {
        let first = try file("report.pdf")
        let folder = try Ops.createFolder(in: root, name: "source")
        let second = try file("report.pdf", in: folder)
        let dest = try Ops.createFolder(in: root, name: "destination")
        XCTAssertThrowsError(try Ops.transfer([first, second], to: dest, move: true))
        let targets = try Ops.transfer([first, second], to: dest, move: false)
        XCTAssertEqual(targets.map(\.lastPathComponent), ["report.pdf", "report 2.pdf"])
        XCTAssertEqual(try targets.map(contents), ["report.pdf", "report.pdf"])
    }

    func testRecursiveTransfersAndOverlappingSourcesAreRejected() throws {
        let folder = try Ops.createFolder(in: root, name: "data")
        let child = try Ops.createFolder(in: folder, name: "sub")
        let item = try file("info", in: child)
        let alias = root.appendingPathComponent("alias")
        try fm.createSymbolicLink(at: alias, withDestinationURL: child)
        for target in [folder, child, alias] {
            XCTAssertThrowsError(try Ops.transfer([folder], to: target, move: false))
            XCTAssertThrowsError(try Ops.transfer([folder], to: target, move: true))
        }
        XCTAssertThrowsError(try Ops.transfer([item, folder], to: root, move: false))
        XCTAssertThrowsError(try Ops.transfer([item, item], to: root, move: true))
        XCTAssertThrowsError(try Ops.transfer([item, alias.appendingPathComponent("info")], to: root, move: true))
        XCTAssertEqual(try contents(item), "info")
        let duplicate = try XCTUnwrap(Ops.transfer([folder], to: root, move: false).first)
        XCTAssertEqual(try contents(duplicate.appendingPathComponent("sub/info")), "info")
    }

    func testDanglingSymlinksOccupyNamesAndCanBeRenamed() throws {
        let source = try file("original")
        let dangling = root.appendingPathComponent("link")
        let nonexistent = root.appendingPathComponent("missing")
        try fm.createSymbolicLink(at: dangling, withDestinationURL: nonexistent)
        XCTAssertThrowsError(try Ops.createFile(in: root, name: "link"))
        XCTAssertThrowsError(try Ops.rename(source, to: "link"))
        let renamed = try Ops.rename(dangling, to: "shortcut")
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: renamed.path), nonexistent.path)
        XCTAssertFalse(fm.fileExists(atPath: nonexistent.path))
    }

    func testRenamePreviewPreservesExtensionsAndHandlesDirectories() throws {
        let txt = try file("Text.txt")
        let hidden = try file(".env")
        let folder = try Ops.createFolder(in: root, name: "V1.2")
        let package = try Ops.createFolder(in: root, name: "Demo.app")
        let urls = [txt, hidden, folder, package]
        let names = Ops.numberedNames(urls, prefix: "文档-", start: 98)
        XCTAssertEqual(names, ["文档-098.txt", "文档-099", "文档-100", "文档-101.app"])
        let renamed = try Ops.batchRename(urls, to: names)
        XCTAssertEqual(renamed.map(\.lastPathComponent), names)
        XCTAssertEqual(try contents(renamed[0]), "Text.txt")
        XCTAssertTrue(renamed[2].hasDirectoryPath)
    }

    func testBatchRenameChecksAllConflictsAndSupportsSwapsAndCaseChanges() throws {
        let a = try file("a")
        let b = try file("b")
        let c = try file("c")
        XCTAssertThrowsError(try Ops.batchRename([a, b], to: ["new", "c"]))
        XCTAssertThrowsError(try Ops.batchRename([a, b], to: ["x", "x"]))
        XCTAssertThrowsError(try Ops.batchRename([a], to: []))
        XCTAssertEqual(try contents(a), "a")
        XCTAssertEqual(try contents(c), "c")
        let swapped = try Ops.batchRename([a, b], to: ["b", "a"])
        XCTAssertEqual(try swapped.map(contents), ["a", "b"])
        let renamed = try Ops.rename(c, to: "C")
        XCTAssertEqual(try contents(renamed), "c")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: root.path).sorted(), ["C", "a", "b"])
    }

    func testMissingSourceStopsBatchAtPreflight() throws {
        let a = try file("first")
        let missing = root.appendingPathComponent("missing")
        let folder = try Ops.createFolder(in: root, name: "destination")
        XCTAssertThrowsError(try Ops.transfer([a, missing], to: folder, move: true))
        XCTAssertEqual(try contents(a), "first")
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: folder.path).isEmpty)
    }
}
