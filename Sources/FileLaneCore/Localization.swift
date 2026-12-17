import Foundation
import UniformTypeIdentifiers

public enum AppLanguage: String, CaseIterable, Sendable {
    case system
    case simplified = "zh-Hans"
    case traditional = "zh-Hant"
    case english = "en"
    case japanese = "ja"

    public static func match(_ identifiers: [String]) -> AppLanguage {
        for identifier in identifiers {
            let language = Locale.Language(identifier: identifier)
            switch language.languageCode?.identifier {
            case "zh": return language.script?.identifier == "Hant" ? .traditional : .simplified
            case "en": return .english
            case "ja": return .japanese
            default: continue
            }
        }
        return .english
    }

    public var resolved: AppLanguage {
        self == .system ? Self.match(Locale.preferredLanguages) : self
    }

    public var locale: Locale {
        if self == .system { return .autoupdatingCurrent }
        return Locale(identifier: rawValue)
    }

    public var title: String {
        switch self {
        case .system: return tr("跟随系统")
        case .simplified: return "简体中文"
        case .traditional: return "繁體中文"
        case .english: return "English"
        case .japanese: return "日本語"
        }
    }

    public static var active: AppLanguage {
        get { store.lock.withLock { store.value } }
        set {
            let language = newValue.resolved
            store.lock.withLock { store.value = language }
        }
    }

    // File scans and archive jobs also construct user-facing messages.
    private final class Store: @unchecked Sendable {
        let lock = NSLock()
        var value = AppLanguage.simplified
    }
    private static let store = Store()

    static let dictionaries: [AppLanguage: [String: String]] = {
        var result: [AppLanguage: [String: String]] = [:]
        for language in allCases where language != .system {
            let directory = language.rawValue + ".lproj"
            // The packaged app uses standard .lproj directories. SwiftPM's
            // executable and tests have a separate resource bundle.
            let url: URL?
            #if SWIFT_PACKAGE
            if Bundle.main.bundleURL.pathExtension == "app" {
                url = Bundle.main.resourceURL?.appendingPathComponent(directory + "/Localizable.strings")
            } else {
                url = Bundle.module.url(forResource: "Localizable", withExtension: "strings",
                                        subdirectory: nil, localization: language.rawValue)
            }
            #else
            url = Bundle.main.resourceURL?.appendingPathComponent(directory + "/Localizable.strings")
            #endif
            if let url, let data = try? Data(contentsOf: url),
               let map = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String] {
                result[language] = map
            }
        }
        return result
    }()

    public func translate(_ key: String) -> String {
        self == .simplified ? key : Self.dictionaries[resolved]?[key] ?? key
    }
}

/// Only authored keys are formatted. Filenames and user input are arguments, never lookup keys.
public func tr(_ key: String, _ values: Any...) -> String {
    let language = AppLanguage.active
    let template = language.translate(key)
    guard !values.isEmpty else { return template }
    return String(format: template, locale: language.locale,
                  arguments: values.map { String(describing: $0) as NSString })
}

public func itemCount(_ count: Int) -> String {
    count == 1 ? tr("1 项") : tr("%@ 项", count)
}

public func fileBytes(_ bytes: Int64) -> String {
    bytes.formatted(.byteCount(style: .file, spellsOutZero: false).locale(AppLanguage.active.locale))
}

// Keep file identity independent of the language displayed in the table.
enum FileKind: Hashable, Sendable {
    case folder, symbolicLink, package, application, encrypted, special, regular(String)

    var title: String {
        switch self {
        case .folder: return tr("文件夹")
        case .symbolicLink: return tr("符号链接")
        case .package: return tr("软件包")
        case .application: return tr("应用程序")
        case .encrypted: return tr("已加密")
        case .special: return tr("特殊项目")
        case .regular(let ext): return Self.description(ext)
        }
    }

    private static func description(_ ext: String) -> String {
        switch ext {
        case "": return tr("文件")
        case "txt": return tr("纯文本文稿")
        case "md", "mdown", "markdown": return tr("Markdown 文稿")
        case "pdf": return tr("PDF 文稿")
        case "rtf", "rtfd": return tr("富文本文稿")
        case "doc", "docx": return tr("Word 文稿")
        case "xls", "xlsx": return tr("Excel 工作簿")
        case "ppt", "pptx": return tr("PowerPoint 演示文稿")
        case "zip", "rar", "7z", "tar", "gz", "xz", "bz2", "tgz": return tr("%@ 压缩包", ext.uppercased())
        default: break
        }
        let format = ext.uppercased()
        if let type = UTType(filenameExtension: ext) {
            if type.conforms(to: .image) { return tr("%@ 图像", format) }
            if type.conforms(to: .movie) { return tr("%@ 视频", format) }
            if type.conforms(to: .audio) { return tr("%@ 音频", format) }
            if type.conforms(to: .sourceCode) { return tr("%@ 源代码", format) }
            if AppLanguage.active == AppLanguage.system.resolved, let title = type.localizedDescription {
                return title
            }
        }
        return tr("%@ 文件", format)
    }
}
