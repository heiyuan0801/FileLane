import Foundation
import AVFoundation
import ImageIO
import UniformTypeIdentifiers
import FileLaneCore

enum ItemCategory: CaseIterable, Sendable {
    case folders, documents, images, media, archives, other

    static func category(for item: FileItem) -> Self {
        if item.isDirectory { return .folders }
        if item.isArchive { return .archives }
        if let type = UTType(filenameExtension: item.fileExtension) {
            if type.conforms(to: .image) { return .images }
            if type.conforms(to: .audiovisualContent) { return .media }
            if type.conforms(to: .text) || type.conforms(to: .pdf) { return .documents }
        }
        switch item.fileExtension {
        case "doc", "docx", "ppt", "pptx", "xls", "xlsx", "md", "pages", "numbers", "key", "rtfd":
            return .documents
        default: return .other
        }
    }
}

struct FileSummary: Sendable {
    private(set) var counts: [ItemCategory: Int] = [:]
    private(set) var bytes: Int64 = 0
    private(set) var incomplete = false

    init(items: [FileItem]) throws {
        var cache: [String: ItemCategory] = [:]
        for item in items {
            try Task.checkCancellation()
            if item.isDirectory {
                counts[.folders, default: 0] += 1
                continue
            }
            let category: ItemCategory
            if let cached = cache[item.fileExtension], !item.isSymlink {
                category = cached
            } else {
                category = ItemCategory.category(for: item)
                if !item.isSymlink { cache[item.fileExtension] = category }
            }
            counts[category, default: 0] += 1
            guard let size = item.size, size >= 0, size <= Int64.max - bytes else {
                incomplete = true
                continue
            }
            bytes += size
        }
    }
}

struct FileDetails: Sendable {
    var excerpt: String?
    var markdown: MarkdownDocument?
    var encoding: String?
    var dimensions: String?
    var pages: Int?
    var duration: String?
    var canThumbnail = false

    static func load(_ item: FileItem) async -> FileDetails {
        var details = FileDetails()
        let url = item.url
        guard url.isFileURL, !item.isDirectory, !item.isSymlink, !Task.isCancelled,
              let values = try? url.resourceValues(forKeys: [.contentTypeKey, .isRegularFileKey,
                                                            .ubiquitousItemDownloadingStatusKey]),
              values.isRegularFile == true, values.ubiquitousItemDownloadingStatus != .notDownloaded
        else { return details }
        details.canThumbnail = true
        let type = values.contentType ?? UTType(filenameExtension: item.fileExtension)
        // RTF and SVG also conform to public.text. Render the document or
        // picture through Quick Look instead of showing its serialization.
        if type?.conforms(to: .rtf) == true || type?.conforms(to: .svg) == true { return details }
        if TextDocument.supports(url) || type?.conforms(to: .text) == true
            || type?.conforms(to: .json) == true || type?.conforms(to: .xml) == true {
            if let doc = try? TextDocument.read(url, limit: 4096) {
                details.excerpt = doc.text.isEmpty ? nil : doc.text
                details.encoding = doc.encoding
                if TextDocument.isMarkdown(url) { details.markdown = MarkdownDocument(doc.text) }
            }
        } else if type?.conforms(to: .image) == true {
            let options = [kCGImageSourceShouldCache: false] as CFDictionary
            if let source = CGImageSourceCreateWithURL(url as CFURL, options),
               let meta = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString: Any],
               let width = meta[kCGImagePropertyPixelWidth] as? Int,
               let height = meta[kCGImagePropertyPixelHeight] as? Int {
                let rotate = (meta[kCGImagePropertyOrientation] as? Int ?? 1) >= 5
                details.dimensions = rotate ? "\(height) × \(width)" : "\(width) × \(height)"
            }
        } else if type?.conforms(to: .pdf) == true {
            if let pdf = CGPDFDocument(url as CFURL), !pdf.isEncrypted || pdf.isUnlocked {
                details.pages = pdf.numberOfPages
            }
        } else if type?.conforms(to: .audiovisualContent) == true,
                  ["mov", "mp4", "m4v", "m4a", "mp3", "aac", "wav", "aiff", "flac", "caf"].contains(item.fileExtension) {
            let asset = AVURLAsset(url: url, options: [AVURLAssetReferenceRestrictionsKey:
                AVAssetReferenceRestrictions.forbidRemoteReferenceToLocal.rawValue
                | AVAssetReferenceRestrictions.forbidLocalReferenceToRemote.rawValue])
            if let seconds = try? await asset.load(.duration).seconds,
               seconds.isFinite, seconds >= 0, seconds < Double(Int32.max) {
                let t = Int(seconds.rounded())
                details.duration = t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60)
                    : String(format: "%d:%02d", t / 60, t % 60)
            }
            if !Task.isCancelled, let track = try? await asset.loadTracks(withMediaType: .video).first,
               let (natural, transform) = try? await track.load(.naturalSize, .preferredTransform) {
                let size = natural.applying(transform)
                if let width = Int(exactly: abs(size.width.rounded())), let height = Int(exactly: abs(size.height.rounded())) {
                    details.dimensions = "\(width) × \(height)"
                }
            }
        }
        return details
    }
}
