import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import FileLane
import FileLaneCore

final class InspectorTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    private func items() throws -> [FileItem] {
        try Catalog.list(root, showHidden: false, query: "", recursive: false, sort: .name, ascending: true)
    }

    func testOverviewOnlyCountsVisibleFilesAndTopLevelFolders() throws {
        let nested = root.appendingPathComponent("Folder", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: false)
        try Data(repeating: 1, count: 500).write(to: nested.appendingPathComponent("omitted.txt"))
        for name in ["a.txt", "b.md", "c.JPG", "d.zip", "e.mp4", "f.mp3", "g.pdf", "other", ".hidden"] {
            try Data(repeating: 1, count: 25).write(to: root.appendingPathComponent(name))
        }
        let summary = try FileSummary(items: items())
        XCTAssertEqual(summary.bytes, 200)
        XCTAssertFalse(summary.incomplete)
        XCTAssertEqual(summary.counts, [.folders: 1, .images: 1, .documents: 3, .media: 2, .archives: 1, .other: 1])
        let empty = try FileSummary(items: [])
        XCTAssertEqual(empty.bytes, 0)
        XCTAssertTrue(empty.counts.isEmpty)
    }

    func testTextExcerptIsBoundedAndNeverFollowsSymbolicLinks() async throws {
        let url = root.appendingPathComponent("note.md")
        let text = "# 标题\n\n**内容**\n" + String(repeating: "文", count: 4_096)
        try Data(text.utf8).write(to: url)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("link.md"), withDestinationURL: url)
        let rows = try items()
        let item = try XCTUnwrap(rows.first { !$0.isSymlink })
        let metadata = await FileDetails.load(item)
        let excerpt = try XCTUnwrap(metadata.excerpt)
        XCTAssertTrue(excerpt.hasPrefix("# 标题"))
        XCTAssertLessThanOrEqual(excerpt.utf8.count, 4096)
        XCTAssertEqual(metadata.encoding, "UTF-8")
        XCTAssertEqual(metadata.markdown?.blocks.first?.style, .header(1))
        let link = try XCTUnwrap(rows.first(where: \.isSymlink))
        let linkDetails = await FileDetails.load(link)
        XCTAssertNil(linkDetails.excerpt)
        XCTAssertFalse(linkDetails.canThumbnail)
    }

    func testDimensionsAndPageCountComeFromFileMetadata() async throws {
        let imageURL = root.appendingPathComponent("test.png")
        let context = try XCTUnwrap(CGContext(data: nil, width: 121, height: 73, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(imageURL as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))

        let pdfURL = root.appendingPathComponent("test.pdf")
        var bounds = CGRect(x: 0, y: 0, width: 100, height: 150)
        let pdf = try XCTUnwrap(CGContext(pdfURL as CFURL, mediaBox: &bounds, nil))
        for _ in 0..<3 { pdf.beginPDFPage(nil); pdf.fill(bounds); pdf.endPDFPage() }
        pdf.closePDF()
        let rows = try items()
        let image = await FileDetails.load(try XCTUnwrap(rows.first { $0.fileExtension == "png" }))
        let document = await FileDetails.load(try XCTUnwrap(rows.first { $0.fileExtension == "pdf" }))
        XCTAssertEqual(image.dimensions, "121 × 73")
        XCTAssertEqual(document.pages, 3)
    }

    func testRichTextAndVectorImagesUseThumbnailsInsteadOfRawMarkup() async throws {
        let examples = [
            "note.rtf": #"{\rtf1\ansi Hello}"#,
            "icon.svg": #"<svg xmlns="http://www.w3.org/2000/svg" width="16" height="16"><circle cx="8" cy="8" r="5"/></svg>"#
        ]
        for (name, body) in examples {
            try Data(body.utf8).write(to: root.appendingPathComponent(name))
        }
        let rows = try items()
        XCTAssertEqual(rows.count, examples.count)
        for row in rows {
            let details = await FileDetails.load(row)
            XCTAssertTrue(details.canThumbnail, row.name)
            XCTAssertNil(details.excerpt, row.name)
            XCTAssertNil(details.encoding, row.name)
        }
    }

    func testSortSubtitlesAreDerivedFromTheActiveKey() throws {
        try Data("一二三".utf8).write(to: root.appendingPathComponent("note.TXT"))
        let item = try XCTUnwrap(items().first)
        XCTAssertNil(SortKey.name.detail(for: item))
        XCTAssertEqual(SortKey.fileExtension.detail(for: item), "TXT")
        XCTAssertEqual(SortKey.kind.detail(for: item), item.kind)
        XCTAssertEqual(SortKey.size.detail(for: item), fileBytes(9))
        for dateKey in [SortKey.modified, .created, .accessed] {
            XCTAssertNotEqual(dateKey.detail(for: item), "—")
        }
    }

    @MainActor func testInspectorWidthsAdaptToSplitAndPersistWithoutClampingUserPreference() throws {
        let name = "FileLaneInspector-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let workspace = Workspace(start: root, defaults: defaults)
        XCTAssertNil(workspace.inspectorWidth)
        workspace.inspectorWidth = 422
        let second = Workspace(start: root, defaults: defaults)
        XCTAssertEqual(second.inspectorWidth, 422)
        XCTAssertEqual(InspectorSizing.width(preference: second.inspectorWidth, room: 910, split: true), 266)
        XCTAssertEqual(InspectorSizing.width(preference: second.inspectorWidth, room: 1200, split: true), 422)
        XCTAssertEqual(InspectorSizing.width(preference: 999, room: 1200, split: false), 460)
        XCTAssertEqual(InspectorSizing.width(preference: 0, room: 1200, split: false), 266)
        second.inspectorWidth = nil
        XCTAssertNil(Workspace(start: root, defaults: defaults).inspectorWidth)
    }
}
