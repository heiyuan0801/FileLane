import Foundation
import XCTest
@testable import FileLaneCore

final class LocalizationTests: XCTestCase {
    func testResolvesSystemLanguageAndScript() {
        XCTAssertEqual(AppLanguage.match(["zh-CN"]), .simplified)
        XCTAssertEqual(AppLanguage.match(["zh-Hans-SG"]), .simplified)
        XCTAssertEqual(AppLanguage.match(["zh-Hant-TW"]), .traditional)
        XCTAssertEqual(AppLanguage.match(["zh-HK"]), .traditional)
        XCTAssertEqual(AppLanguage.match(["fr-FR", "ja-JP"]), .japanese)
        XCTAssertEqual(AppLanguage.match(["en-GB", "zh-Hans"]), .english)
        XCTAssertEqual(AppLanguage.match(["de-DE"]), .english)
    }

    func testAllTranslationsMatchSourceKeysAndPlaceholderCounts() throws {
        let source = try XCTUnwrap(AppLanguage.dictionaries[.simplified])
        XCTAssertGreaterThan(source.count, 380)
        for language in AppLanguage.allCases where language != .system {
            let translated = try XCTUnwrap(AppLanguage.dictionaries[language])
            XCTAssertEqual(Set(translated.keys), Set(source.keys), language.rawValue)
            for (key, value) in translated {
                XCTAssertFalse(value.isEmpty)
                XCTAssertEqual(key.filter { $0 == "%" }.count, value.filter { $0 == "%" }.count,
                               "\(language) \(key) · \(value)")
                XCTAssertFalse(value.replacingOccurrences(of: "%@", with: "").contains("%"))
            }
        }
        XCTAssertEqual(AppLanguage.english.translate("文件夹置顶"), "Folders First")
        XCTAssertEqual(AppLanguage.traditional.translate("扩展名"), "副檔名")
        XCTAssertEqual(AppLanguage.japanese.translate("大小"), "サイズ")
    }

    func testLanguageSwitchKeepsMetadataIdentityAndDoesNotInterpretFileNames() throws {
        let saved = AppLanguage.active
        defer { AppLanguage.active = saved }
        let path = "项目 100% %1$@ %@ \\n.txt"
        let row = FileItem(url: URL(fileURLWithPath: "/tmp/" + path), name: path,
                           isDirectory: false, isSymlink: false, size: 1, modified: nil, created: nil,
                           accessed: nil, fileExtension: "txt", fileKind: .regular("txt"))
        let original = Set([row])
        AppLanguage.active = .english
        XCTAssertEqual(row.kind, "Plain Text")
        XCTAssertEqual(tr("无法读取“%@”。", path), "Could not read “\(path)”.")
        XCTAssertEqual(itemCount(1), "1 item")
        XCTAssertEqual(itemCount(2), "2 items")
        AppLanguage.active = .traditional
        XCTAssertEqual(row.kind, "純文字文件")
        XCTAssertTrue(original.contains(row))
        XCTAssertEqual(row.name, path)
        AppLanguage.active = .japanese
        XCTAssertEqual(row.kind, "標準テキスト")
        XCTAssertEqual(Catalog.compare([row], with: [row])[row.url], .same)
    }
}
