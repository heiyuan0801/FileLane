import Foundation
import CoreFoundation
import Darwin

/// A bounded, local-only text read used by the inspector and the space-bar panel.
public struct TextDocument: Sendable {
    public let text: String
    public let encoding: String
    public let truncated: Bool

    static let gb18030 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
        UInt32(CFStringEncodings.GB_18030_2000.rawValue)))

    public static let previewLimit = 2 * 1024 * 1024
    public static func isMarkdown(_ url: URL) -> Bool {
        ["md", "markdown", "mdown", "mkd", "mdx"].contains(url.pathExtension.lowercased())
    }

    public static func supports(_ url: URL) -> Bool {
        if isMarkdown(url) { return true }
        if ["README", "LICENSE", "NOTICE", "CHANGELOG", "Makefile", "Dockerfile"].contains(url.lastPathComponent) { return true }
        return ["txt", "text", "log", "csv", "tsv", "json", "yaml", "yml", "toml", "ini", "conf", "srt", "vtt",
                "swift", "py", "rb", "js", "ts", "jsx", "tsx", "java", "c", "cpp", "h", "rs", "go", "sh", "css"]
            .contains(url.pathExtension.lowercased())
    }

    public static func read(_ url: URL, limit: Int = previewLimit) throws -> Self {
        guard url.isFileURL, limit >= 1, limit <= previewLimit else { throw CocoaError(.fileReadUnsupportedScheme) }
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { throw CocoaError(.fileReadUnknown) }
        let data = try file.read(upToCount: limit + 1) ?? Data()
        return try decode(data.prefix(limit), truncated: data.count > limit)
    }

    static func decode(_ data: Data, truncated: Bool) throws -> Self {
        let encodings: [([UInt8], String.Encoding, String)] = [
            ([0xff, 0xfe, 0x00, 0x00], .utf32LittleEndian, "UTF-32 LE"),
            ([0x00, 0x00, 0xfe, 0xff], .utf32BigEndian, "UTF-32 BE"),
            ([0xef, 0xbb, 0xbf], .utf8, "UTF-8"),
            ([0xff, 0xfe], .utf16LittleEndian, "UTF-16 LE"),
            ([0xfe, 0xff], .utf16BigEndian, "UTF-16 BE")
        ]
        func string(_ bytes: Data, as encoding: String.Encoding) -> String? {
            // A byte budget may split a code point or a UTF-16 surrogate pair.
            for end in 0...(truncated ? min(3, bytes.count) : 0) {
                if let value = String(data: bytes.dropLast(end), encoding: encoding) { return value }
            }
            return nil
        }
        for (bom, encoding, label) in encodings where data.starts(with: bom) {
            guard let text = string(data.dropFirst(bom.count), as: encoding) else { throw CocoaError(.fileReadInapplicableStringEncoding) }
            return Self(text: text, encoding: label, truncated: truncated)
        }
        if data.contains(0) { throw CocoaError(.fileReadCorruptFile) }
        if let text = string(data, as: .utf8) {
            return Self(text: text, encoding: "UTF-8", truncated: truncated)
        }
        if let text = string(data, as: gb18030) {
            return Self(text: text, encoding: "GB 18030", truncated: truncated)
        }
        if let text = string(data, as: .windowsCP1252) {
            return Self(text: text, encoding: "Windows-1252", truncated: truncated)
        }
        throw CocoaError(.fileReadInapplicableStringEncoding)
    }
}
