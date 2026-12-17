import Foundation
import XCTest
@testable import FileLaneCore

final class SpotlightTests: XCTestCase {
    func testSpotlightPredicateBindsInputAndFiltersMetadata() {
        let name = "100%'\"%@%K"
        let predicate = Spotlight.predicate(SearchFilter("\(name) ext:png,jpg type:file size:>=1KiB size:<2KB"))
        var attributes: [String: Any] = [
            NSMetadataItemFSNameKey: name + ".PNG",
            NSMetadataItemContentTypeKey: "public.png",
            NSMetadataItemFSSizeKey: 1024
        ]
        XCTAssertTrue(predicate.evaluate(with: attributes))
        attributes[NSMetadataItemFSSizeKey] = 2000
        XCTAssertFalse(predicate.evaluate(with: attributes))
        attributes[NSMetadataItemFSSizeKey] = 1024
        attributes[NSMetadataItemFSNameKey] = "OTHER.png"
        XCTAssertFalse(predicate.evaluate(with: attributes))
        attributes[NSMetadataItemFSNameKey] = name + ".md"
        XCTAssertFalse(predicate.evaluate(with: attributes))
    }

    func testMaterializeRechecksHiddenDeletedAndDuplicatePaths() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let group = root.appendingPathComponent("Group", isDirectory: true)
        try fm.createDirectory(at: group, withIntermediateDirectories: false)
        let paths = ["a10.txt", ".hidden.txt", "a2.txt", "other.md", "Group/nested.txt"].map {
            root.appendingPathComponent($0, isDirectory: false)
        }
        for url in paths { try Data([1, 2, 3]).write(to: url) }
        let candidates = paths.map(\.path) + [paths[0].path, root.path + "/removed.txt", group.path]
        let results = try Spotlight.materialize(candidates, filter: SearchFilter("ext:txt size:>=3B"),
                                                showHidden: false, sort: .name, ascending: true)
        XCTAssertEqual(results.map(\.name), ["a2.txt", "a10.txt", "nested.txt"])
        let files = try Spotlight.materialize(candidates, filter: SearchFilter("type:file"),
                                              showHidden: true, sort: .name, ascending: false)
        XCTAssertEqual(Set(files.map(\.url)), Set(paths))
        let groups = try Spotlight.materialize(candidates, filter: SearchFilter("type:folder"),
                                               showHidden: false, sort: .name, ascending: true)
        XCTAssertEqual(groups.map(\.url), [group])
    }

    func testEmptyAndInvalidSearch() async throws {
        let empty = try await Spotlight.search(query: "  \n ", showHidden: true, sort: .kind, ascending: false)
        XCTAssertTrue(empty.items.isEmpty)
        XCTAssertFalse(empty.limited)
        do {
            _ = try await Spotlight.search(query: "\0", showHidden: true, sort: .name, ascending: true)
            XCTFail("Invalid search should fail without starting Spotlight")
        } catch Spotlight.Failure.invalid {}
    }

    func testCancelledSearch() async throws {
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await Spotlight.search(query: "ext:txt", showHidden: true, sort: .size, ascending: false)
        }
        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {}
    }

    func testOneShotQueryWithNoMatches() async throws {
        // Use a unique extension. The test does not depend on user files being indexed.
        do {
            let result = try await Spotlight.search(query: "ext:\(UUID().uuidString)", showHidden: false,
                                                    sort: .modified, ascending: false)
            XCTAssertTrue(result.items.isEmpty)
            XCTAssertFalse(result.limited)
        } catch Spotlight.Failure.unavailable {
            throw XCTSkip("Spotlight unavailable")
        }
    }
}
