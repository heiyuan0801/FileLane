import AppKit
import FileLaneCore

/// AppKit services are delivered over a private pasteboard, including at cold launch.
/// Never read the general clipboard and never interpret paths as commands.
@MainActor
final class FinderServices: NSObject {
    let receive: ([URL], Bool) -> Void

    init(receive: @escaping ([URL], Bool) -> Void) { self.receive = receive }

    static func urls(in board: NSPasteboard) -> [URL] {
        var urls = (board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        if urls.isEmpty, let paths = board.propertyList(forType: .init("NSFilenamesPboardType")) as? [String] {
            urls = paths.filter { $0.hasPrefix("/") }.map { URL(fileURLWithPath: $0) }
        }
        var seen = Set<String>()
        return urls.filter {
            $0.isFileURL && ($0.host?.isEmpty != false || $0.host == "localhost")
                && $0.path.hasPrefix("/") && seen.insert($0.standardizedFileURL.path).inserted
        }
    }

    @objc(openFromFinder:userData:error:)
    func openFromFinder(_ board: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let urls = Self.urls(in: board)
        guard !urls.isEmpty else {
            error.pointee = tr("请在访达中选择文件或文件夹。") as NSString
            return
        }
        receive(urls, userData == "reveal")
    }
}

extension Workspace {
    // Keep each Finder selection in its own directory, including selections
    // spanning multiple folders in a Finder search.
    func receiveLocations(_ files: [URL]) {
        let grouped = Dictionary(grouping: files, by: { $0.deletingLastPathComponent().asFolder })
        var ordered = [URL]()
        var seen = Set<URL>()
        for file in files {
            let folder = file.deletingLastPathComponent().asFolder
            if seen.insert(folder).inserted { ordered.append(folder) }
        }
        receive(ordered.map(OpenTarget.folder))
        for folder in ordered {
            guard let (_, pane) = existingPane(for: folder), let urls = grouped[folder] else { continue }
            pane.revealFiles(urls)
        }
    }
}
