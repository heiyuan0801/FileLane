import XCTest
@testable import FileLaneCore

final class TextDocumentTests: XCTestCase {
    func testUTF8AndUTF16WithBOM() throws {
        let sample = "文件预览 🎥\nsecond line"
        for (encoding, prefix) in [(String.Encoding.utf8, [0xef, 0xbb, 0xbf] as [UInt8]),
                                   (.utf16LittleEndian, [0xff, 0xfe]), (.utf16BigEndian, [0xfe, 0xff]),
                                   (.utf32LittleEndian, [0xff, 0xfe, 0, 0]), (.utf32BigEndian, [0, 0, 0xfe, 0xff])] {
            let data = try Data(prefix) + XCTUnwrap(sample.data(using: encoding))
            let result = try TextDocument.decode(data, truncated: false)
            XCTAssertEqual(result.text, sample)
            XCTAssertFalse(result.truncated)
        }
        XCTAssertEqual(try TextDocument.decode(Data(), truncated: false).text, "")
    }

    func testLegacySimplifiedChinese() throws {
        let gbk = Data([0xd6, 0xd0, 0xce, 0xc4, 0x0d, 0x0a, 0x41])
        let doc = try TextDocument.decode(gbk, truncated: false)
        XCTAssertEqual(doc.text, "中文\r\nA")
        XCTAssertEqual(doc.encoding, "GB 18030")
    }

    func testBoundedReadDoesNotSplitMultibyteCharacter() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).txt")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("第一段🌳第二段".utf8).write(to: url)
        for limit in 9...12 {
            let preview = try TextDocument.read(url, limit: limit)
            XCTAssertTrue(preview.truncated)
            XCTAssertEqual(preview.text, "第一段")
            XCTAssertEqual(preview.encoding, "UTF-8")
        }
        XCTAssertEqual(try TextDocument.read(url).text, "第一段🌳第二段")
        XCTAssertThrowsError(try TextDocument.read(url, limit: Int.max))
    }

    func testRejectsBinaryFoldersAndSpecialFiles() throws {
        XCTAssertThrowsError(try TextDocument.decode(Data([0,1,0,1,0]), truncated: false))
        XCTAssertThrowsError(try TextDocument.read(FileManager.default.temporaryDirectory))
        XCTAssertThrowsError(try TextDocument.read(URL(fileURLWithPath: "/dev/null")))
        XCTAssertThrowsError(try TextDocument.read(XCTUnwrap(URL(string: "https://example.com/notes.md"))))
    }

    func testRoutingToNativeQuickLookAndTextReader() {
        for suffix in ["txt", "TXT", "md", "MARKDOWN", "log", "json", "csv", "swift"] {
            XCTAssertTrue(TextDocument.supports(URL(fileURLWithPath: "/文档." + suffix)))
        }
        for suffix in ["pdf", "png", "jpg", "mp4", "mov", "rtf", "docx", "pptx", "xls", "zip"] {
            XCTAssertFalse(TextDocument.supports(URL(fileURLWithPath: "/文档." + suffix)))
        }
    }
}
