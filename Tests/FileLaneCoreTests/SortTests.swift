import Foundation
import XCTest
@testable import FileLaneCore

final class SortTests: XCTestCase {
    private func row(_ name: String, folder: Bool = false, bytes: Int64? = nil,
                     modified: Double? = nil, created: Double? = nil, accessed: Double? = nil) -> FileItem {
        let url = URL(fileURLWithPath: "/fixture/" + name, isDirectory: folder)
        let ext = folder ? "" : url.pathExtension.lowercased()
        return FileItem(url: url, name: name, isDirectory: folder, isSymlink: false, size: bytes,
                        modified: modified.map(Date.init(timeIntervalSinceReferenceDate:)),
                        created: created.map(Date.init(timeIntervalSinceReferenceDate:)),
                        accessed: accessed.map(Date.init(timeIntervalSinceReferenceDate:)),
                        fileExtension: ext, fileKind: folder ? .folder : .regular(ext))
    }

    private func names(_ input: [FileItem], _ sort: SortKey, ascending: Bool = true,
                       foldersFirst: Bool = true) throws -> [String] {
        var rows = input
        try Catalog.sortItems(&rows, by: sort, ascending: ascending, foldersFirst: foldersFirst)
        return rows.map(\.name)
    }

    func testDatesUseIndependentFieldsAndUnknownValuesAlwaysSortLast() throws {
        let rows = [row("z"), row("a", modified: 1, created: 2, accessed: 3),
                    row("b", modified: 3, created: 1, accessed: 2), row("c", modified: 2, created: 3, accessed: 1)]
        XCTAssertEqual(try names(rows, .modified), ["a", "c", "b", "z"])
        XCTAssertEqual(try names(rows, .created, ascending: false), ["c", "a", "b", "z"])
        XCTAssertEqual(try names(rows, .accessed, ascending: false), ["a", "b", "c", "z"])
        for key in [SortKey.modified, .created, .accessed] {
            XCTAssertTrue(key.isDate)
            XCTAssertFalse(key.defaultAscending)
            XCTAssertEqual(try names(rows, key).last, "z")
            XCTAssertEqual(try names(rows, key, ascending: false).last, "z")
        }
    }

    func testExtensionSortGroupsCaseVariantsAndUsesNaturalTieBreaks() throws {
        let rows = [row("z.TXT"), row("b.md"), row("a10.txt"), row("a2.TxT"), row("Readme")]
        XCTAssertEqual(try names(rows, .fileExtension), ["Readme", "b.md", "a2.TxT", "a10.txt", "z.TXT"])
        XCTAssertEqual(try names(rows, .fileExtension, ascending: false), ["a2.TxT", "a10.txt", "z.TXT", "b.md", "Readme"])
    }

    func testFolderGroupingCanBeDisabledAndSizeUsesBytes() throws {
        let rows = [row("z", folder: true), row("a", bytes: 1_010), row("b", bytes: 990), row("c", bytes: 0)]
        XCTAssertEqual(try names(rows, .size), ["z", "c", "b", "a"])
        XCTAssertEqual(try names(rows, .name, foldersFirst: false), ["a", "b", "c", "z"])
        XCTAssertEqual(try names(rows, .size, ascending: false, foldersFirst: false), ["a", "b", "c", "z"])
        XCTAssertEqual(try names(rows, .size, ascending: true, foldersFirst: false), ["c", "b", "a", "z"])
        XCTAssertEqual(Set(SortKey.allCases.filter(\.defaultAscending)), [.kind, .name, .fileExtension])
    }

    func testRealDirectoryAndSpotlightMaterializationUseSameFieldsAndOrdering() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let folder = root.appendingPathComponent("Z.folder", isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: root) }
        let file = root.appendingPathComponent("A.TXT")
        try Data("Test".utf8).write(to: file)
        let local = try Catalog.list(root, showHidden: false, query: "", recursive: false,
                                     sort: .name, ascending: true, foldersFirst: false)
        let indexed = try Spotlight.materialize([folder.path, file.path], filter: SearchFilter(""), showHidden: false,
                                                sort: .name, ascending: true, foldersFirst: false)
        XCTAssertEqual(local.map(\.name), ["A.TXT", "Z.folder"])
        XCTAssertEqual(local.map(\.name), indexed.map(\.name))
        XCTAssertEqual(local.map(\.fileExtension), ["txt", ""])
        let values = try file.resourceValues(forKeys: [.creationDateKey, .contentAccessDateKey])
        XCTAssertEqual(local.first?.created, values.creationDate)
        XCTAssertEqual(indexed.first?.accessed, values.contentAccessDate)
        XCTAssertNotNil(local.first?.created)
        XCTAssertNotNil(local.first?.accessed)
        for keyword in ["type:資料夾", "type:フォルダ", "type:folder"] {
            XCTAssertEqual(SearchFilter(keyword).directories, true)
        }
        for keyword in ["type:檔案", "type:ファイル", "type:file"] {
            XCTAssertEqual(SearchFilter(keyword).directories, false)
        }
    }
}
