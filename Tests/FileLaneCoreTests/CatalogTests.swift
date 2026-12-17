import Foundation
import XCTest
@testable import FileLaneCore

final class CatalogTests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        try fm.removeItem(at: root)
    }

    private func folder(_ name: String) throws -> URL {
        let url = root.appendingPathComponent(name, isDirectory: true)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @discardableResult
    private func file(_ relativePath: String, bytes: Int = 1, time: TimeInterval = 100) throws -> URL {
        let url = root.appendingPathComponent(relativePath, isDirectory: false)
        try Data(repeating: 65, count: bytes).write(to: url)
        try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: time)], ofItemAtPath: url.path)
        return url
    }

    private func list(_ url: URL? = nil, query: String = "", recursive: Bool = false, hidden: Bool = false,
                      sort: SortKey = .name, ascending: Bool = true) throws -> [FileItem] {
        try Catalog.list(url ?? root, showHidden: hidden, query: query,
                         recursive: recursive, sort: sort, ascending: ascending)
    }

    func testShallowNavigationHiddenFilesAndNaturalSort() throws {
        _ = try folder("z")
        try file("z/nested")
        try file("a10")
        try file("a2")
        try file(".dot")
        XCTAssertEqual(try list().map(\.name), ["z", "a2", "a10"])
        XCTAssertEqual(try list(ascending: false).map(\.name), ["z", "a10", "a2"])
        XCTAssertEqual(try list(query: "   ", recursive: true).map(\.name), ["z", "a2", "a10"])
        XCTAssertTrue(try list(hidden: true).contains { $0.name == ".dot" })
    }

    func testSearchCombinesTermsAndSizes() throws {
        _ = try folder("套件")
        try file("套件/Notes Project.TXT", bytes: 1024)
        try file("套件/Project.md", bytes: 1000)
        try file("Project.swift", bytes: 8192)
        XCTAssertEqual(try list(query: "ext:TXT").count, 0)
        XCTAssertEqual(try list(query: "proj notes ext:.txt,md size:>1KB size:<=1KiB",
                                recursive: true).map(\.name), ["Notes Project.TXT"])
        XCTAssertEqual(try list(query: "ext:md size:=0.001MB", recursive: true).map(\.name), ["Project.md"])
        XCTAssertEqual(try list(query: "size:>=1KiB", recursive: true).count, 2)
        XCTAssertEqual(try list(query: "type:folder", recursive: true).map(\.name), ["套件"])
        XCTAssertEqual(try list(query: "type:文件", recursive: true).count, 3)
    }

    func testLinksAndPackagesDoNotExpandDuringSearch() throws {
        let dir = try folder("dir")
        _ = try folder("Demo.app/Contents")
        _ = try folder(".private")
        try file("Demo.app/Contents/inside.txt")
        try file("dir/a.txt")
        try file(".private/secret.txt")
        let link = root.appendingPathComponent("dir-link")
        try fm.createSymbolicLink(at: link, withDestinationURL: dir)
        try fm.createSymbolicLink(at: dir.appendingPathComponent("loop"), withDestinationURL: root)
        try fm.createSymbolicLink(atPath: root.appendingPathComponent("broken").path, withDestinationPath: "missing")

        let items = try list()
        XCTAssertEqual(items.first { $0.name == "Demo.app" }?.isDirectory, false)
        XCTAssertEqual(items.first { $0.name == "dir-link" }?.isDirectory, true)
        XCTAssertEqual(items.first { $0.name == "broken" }?.isSymlink, true)
        XCTAssertEqual(try list(link, query: "ext:txt").map(\.url), [link.appendingPathComponent("a.txt")])
        XCTAssertEqual(try list(query: "ext:txt", recursive: true).map(\.name), ["a.txt"])
        XCTAssertEqual(try list(query: "ext:txt", recursive: true, hidden: true).map(\.name), ["a.txt", "secret.txt"])
    }

    func testRecursiveResultsRetainFullPathAndDistinctIdentity() throws {
        _ = try folder("one")
        _ = try folder("two")
        let first = try file("one/资料 #1%2F.txt")
        let second = try file("two/资料 #1%2F.txt")
        let files = try list(query: "资料", recursive: true)
        XCTAssertEqual(files.map(\.id), [first, second])
        XCTAssertEqual(Set(files).count, 2)
    }

    func testSortBySizeAndModificationTime() throws {
        _ = try folder("z")
        try file("b.txt", bytes: 12, time: 200)
        try file("a.txt", bytes: 12, time: 300)
        try file("c.txt", bytes: 4, time: 100)
        XCTAssertEqual(try list(sort: .size).map(\.name), ["z", "c.txt", "a.txt", "b.txt"])
        XCTAssertEqual(try list(sort: .size, ascending: false).map(\.name), ["z", "a.txt", "b.txt", "c.txt"])
        XCTAssertEqual(try list(sort: .modified).map(\.name), ["z", "c.txt", "b.txt", "a.txt"])
        XCTAssertEqual(try list(sort: .kind).map(\.name), ["z", "a.txt", "b.txt", "c.txt"])
    }

    func testOneLevelCompare() throws {
        let left = try folder("one"), right = try folder("two")
        for prefix in ["one", "two"] {
            try file("\(prefix)/same")
            try file("\(prefix)/size", bytes: prefix == "one" ? 100 : 1)
            try file("\(prefix)/time", time: prefix == "one" ? 100 : 200)
        }
        try file("one/unique")
        try file("one/other")
        _ = try folder("two/other")
        let items = try list(left)
        let diffs = Catalog.compare(items, with: try list(right))
        let byName = Dictionary(uniqueKeysWithValues: diffs.map { ($0.key.lastPathComponent, $0.value) })
        XCTAssertEqual(byName, ["same": .same, "size": .different, "time": .different,
                                "other": .different, "unique": .onlyHere])
    }

    func testInvalidRootThrowsAndCancelledListStops() async throws {
        XCTAssertThrowsError(try list(root.appendingPathComponent("missing")))
        let url = try file("not-folder")
        XCTAssertThrowsError(try list(url))
        let base = try XCTUnwrap(root)
        let task = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return try Catalog.list(base, showHidden: true, query: "x", recursive: true,
                                    sort: .kind, ascending: false)
        }
        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {}
    }
}
