import Foundation
import ImageIO
import XCTest
import FileLaneCore

final class BrandingTests: XCTestCase {
    private let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()

    private func readPlist(_ path: String) throws -> [String: Any] {
        let data = try Data(contentsOf: root.appendingPathComponent(path))
        return try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    }

    func testNameAndFinderServiceIdentityAcrossLocalizations() throws {
        let info = try readPlist("Resources/Info.plist")
        XCTAssertEqual(info["CFBundleIdentifier"] as? String, "local.wenjian.explorer")
        for key in ["CFBundleName", "CFBundleDisplayName", "CFBundleExecutable"] {
            XCTAssertEqual(info[key] as? String, "FileLane", key)
        }
        let services = try XCTUnwrap(info["NSServices"] as? [[String: Any]])
        let locales = try XCTUnwrap(info["CFBundleLocalizations"] as? [String])
        XCTAssertEqual(Set(locales), Set(AppLanguage.allCases.filter { $0 != .system }.map(\.rawValue)))
        for locale in locales {
            let dir = "Sources/FileLaneCore/Resources/\(locale).lproj/"
            let localized = try readPlist(dir + "InfoPlist.strings")
            let strings = try readPlist(dir + "Localizable.strings")
            let titles = try readPlist(dir + "ServicesMenu.strings")
            for key in ["CFBundleName", "CFBundleDisplayName"] {
                XCTAssertEqual(localized[key] as? String, "FileLane", locale)
            }
            XCTAssertEqual(strings["FileLane"] as? String, "FileLane", locale)
            for key in ["关于 FileLane", "退出 FileLane", "FileLane 桌面模式", "呼出 FileLane"] {
                XCTAssertTrue(try XCTUnwrap(strings[key] as? String).contains("FileLane"), locale + " " + key)
            }
            for service in services {
                XCTAssertEqual(service["NSPortName"] as? String, info["CFBundleExecutable"] as? String)
                let title = try XCTUnwrap((service["NSMenuItem"] as? [String: String])?["default"])
                XCTAssertTrue(try XCTUnwrap(titles[title] as? String).contains("FileLane"), locale)
            }
        }
    }

    func testMacIconCatalogHasCompleteTransparentRenditions() throws {
        let info = try readPlist("Resources/Info.plist")
        let name = try XCTUnwrap(info["CFBundleIconFile"] as? String)
        let set = root.appendingPathComponent("Resources/Assets.xcassets/\(name).appiconset", isDirectory: true)
        let data = try Data(contentsOf: set.appendingPathComponent("Contents.json"))
        let manifest = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let entries = try XCTUnwrap(manifest["images"] as? [[String: String]])
        XCTAssertEqual(entries.count, 10)
        for points in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let entry = try XCTUnwrap(entries.first {
                    $0["idiom"] == "mac" && $0["size"] == "\(points)x\(points)" && $0["scale"] == "\(scale)x"
                })
                let url = set.appendingPathComponent(try XCTUnwrap(entry["filename"]))
                let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
                let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
                XCTAssertEqual(image.width, points * scale)
                XCTAssertEqual(image.height, points * scale)
                XCTAssertTrue([.first, .last, .premultipliedFirst, .premultipliedLast].contains(image.alphaInfo))
            }
        }
    }
}
