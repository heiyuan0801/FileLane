import XCTest
import Darwin
@testable import FileLaneCore

final class ArchiveTests: XCTestCase {
    var root: URL!
    var folder: URL!
    var data: Data!
    var sample: URL!
    var note: URL!
    var output: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("FileLane-\(UUID())", isDirectory: true)
        folder = root.appendingPathComponent("项目 O'Brien #1", isDirectory: true)
        let docs = folder.appendingPathComponent("资料", isDirectory: true)
        sample = docs.appendingPathComponent("文件 100% & #?.bin")
        note = root.appendingPathComponent("说明.md")
        output = root.appendingPathComponent("output", isDirectory: true)
        for item in [docs, output!, folder.appendingPathComponent("空 目录")] {
            try FileManager.default.createDirectory(at: item, withIntermediateDirectories: true)
        }
        data = Data((0..<8192).map { _ in UInt8.random(in: 0...255) })
        data.append(Data(repeating: 42, count: 300_000))
        try data.write(to: sample)
        try Data("中文 Markdown".utf8).write(to: note)
        try Data().write(to: folder.appendingPathComponent("空.txt"))
        try Data("隐藏".utf8).write(to: folder.appendingPathComponent(".hidden"))
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    private func command(_ command: String, _ args: [String], cwd: URL? = nil) throws {
        let process = Process()
        process.currentDirectoryURL = cwd ?? root
        process.executableURL = URL(fileURLWithPath: command)
        process.arguments = args
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, "\(command) \(args)")
    }

    private func roundTrip(_ format: ArchiveFormat) throws {
        let archive = try Archives.compress([folder, note], format: format)
        XCTAssertEqual(archive.lastPathComponent, "归档." + format.rawValue)
        let contents = try Archives.index(archive)
        XCTAssertEqual(contents.members.count, 7)
        XCTAssertEqual(try contents.list().map(\.name), [folder.lastPathComponent, note.lastPathComponent])
        XCTAssertEqual(try contents.list(in: folder.lastPathComponent).count, 4)
        let hits = try contents.list(query: "ext:bin size:>300KB")
        let file = try XCTUnwrap(hits.first)
        XCTAssertEqual(file.name, sample.lastPathComponent)
        XCTAssertFalse(file.url.isFileURL)
        let member = try XCTUnwrap(contents.member(for: file.url))
        XCTAssertEqual(member.path, "项目 O'Brien #1/资料/文件 100% & #?.bin")
        XCTAssertEqual(member.size, Int64(data.count))
        let parent = try XCTUnwrap(Archives.extract(contents, into: output).first)
        XCTAssertEqual(try Data(contentsOf: parent.appendingPathComponent(member.path)), data)
        XCTAssertEqual(try Data(contentsOf: parent.appendingPathComponent("说明.md")), try Data(contentsOf: note))
        XCTAssertEqual(try Data(contentsOf: parent.appendingPathComponent("项目 O'Brien #1/空.txt")), Data())
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: parent.appendingPathComponent("项目 O'Brien #1/空 目录").path), [])
        XCTAssertEqual(try Data(contentsOf: parent.appendingPathComponent("项目 O'Brien #1/.hidden")), Data("隐藏".utf8))
        try command("/usr/bin/bsdtar", ["-tf", archive.path])
    }

    func testZipRoundtrip() throws { try roundTrip(.zip) }
    func testTarRoundtrip() throws { try roundTrip(.tar) }
    func testTarGzipRoundtrip() throws { try roundTrip(.tarGzip) }
    func testSevenZipRoundtrip() throws { try roundTrip(.sevenZip) }

    func testPreviewOnlySelectedMembersAndCleanup() throws {
        let archive = try Archives.compress([folder, note])
        let contents = try Archives.index(archive)
        var preview: ArchivePreview? = try Archives.preview(contents, paths: [note.lastPathComponent])
        let file = try XCTUnwrap(preview?.urls.first)
        XCTAssertEqual(try Data(contentsOf: file), try Data(contentsOf: note))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path), ["说明.md"])
        preview = nil
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertThrowsError(try Archives.preview(contents, paths: [folder.lastPathComponent]))
        XCTAssertThrowsError(try Archives.preview(contents, paths: ["missing.txt"]))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: output.path), [])
    }

    func testSelectedFolderAndNestedFile() throws {
        let archive = try Archives.compress([folder, note])
        let contents = try Archives.index(archive)
        let dir = folder.lastPathComponent
        let urls = try Archives.extract(contents, into: output, layout: .contents, selecting: [dir + "/资料"], relativeTo: dir)
        XCTAssertEqual(urls.map(\.lastPathComponent), ["资料"])
        XCTAssertEqual(try Data(contentsOf: urls[0].appendingPathComponent(sample.lastPathComponent)), data)
        let file = try Archives.extract(contents, into: output, layout: .contents,
                                        selecting: [dir + "/资料/" + sample.lastPathComponent], relativeTo: dir + "/资料")
        XCTAssertEqual(file.map(\.lastPathComponent), [sample.lastPathComponent])
        XCTAssertEqual(try Data(contentsOf: file[0]), data)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: output.path).count, 2)
    }

    func testNoOverwriteAndNoWritingInsideSource() throws {
        let original = try Archives.compress([note])
        let duplicate = try Archives.compress([note])
        XCTAssertEqual(duplicate.lastPathComponent, "说明.md 2.zip")
        let contents = try Archives.index(original)
        let direct = try Archives.extract(contents, into: root, layout: .contents)
        XCTAssertEqual(direct.first?.lastPathComponent, "说明 2.md")
        XCTAssertEqual(try Data(contentsOf: note), Data("中文 Markdown".utf8))
        let group1 = try Archives.extract(contents, into: output)
        let group2 = try Archives.extract(contents, into: output)
        XCTAssertNotEqual(group1, group2)
        XCTAssertThrowsError(try Archives.compress([folder], in: folder))
        XCTAssertThrowsError(try Archives.compress([folder, sample]))
        XCTAssertThrowsError(try Archives.compress([note], name: "../unsafe"))
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: root.path).contains { $0.hasPrefix(".wenjian-") })
    }

    func testUntrustedPathsAreRejected() throws {
        for path in ["../secret", "/tmp/outside", "a/../../b", "C:\\dir", "\\\\share", "relative\\..\\oops", "a\0b",
                     "dir/..\u{2f}\u{301}bad", "./D:drive"] {
            XCTAssertThrowsError(try Archives.normalizedPath(path), path)
        }
        XCTAssertEqual(try Archives.normalizedPath("./文档//图片/"), "文档/图片")
    }

    func testArchiveWithTraversalHeaderCannotWrite() throws {
        // An ASCII basename uses a plain tar header, with no overriding PAX path record.
        let file = root.appendingPathComponent("file.txt")
        try Data("fixture".utf8).write(to: file)
        let archive = try Archives.compress([file], format: .tar)
        var bytes = try Data(contentsOf: archive)
        XCTAssertEqual(bytes[156], 48)
        // Construct a well-formed tar header with a traversal path.
        bytes.replaceSubrange(0..<100, with: Data(repeating: 0, count: 100))
        let path = Data("../outside.txt".utf8)
        bytes.replaceSubrange(0..<path.count, with: path)
        bytes.replaceSubrange(148..<156, with: Data(repeating: 32, count: 8))
        let sum = bytes.prefix(512).reduce(0) { $0 + Int($1) }
        bytes.replaceSubrange(148..<156, with: Data((String(format: "%06o", sum) + "\0 ").utf8))
        try bytes.write(to: archive)
        XCTAssertThrowsError(try Archives.index(archive)) { error in
            XCTAssertEqual(error as? ArchiveFailure, .unsafePath("../outside.txt"))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("outside.txt").path))
    }

    func testFileModificationAndMalformedZip() throws {
        let archive = try Archives.compress([note])
        let index = try Archives.index(archive)
        try Data("not an archive".utf8).write(to: archive)
        XCTAssertThrowsError(try Archives.index(archive))
        XCTAssertThrowsError(try Archives.extract(index, into: output)) { error in
            XCTAssertEqual(error as? ArchiveFailure, .changed)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: output.path), [])
    }

    func testSystemZipWithImplicitDirectoriesAndEncryptedPayload() throws {
        let archive = root.appendingPathComponent("system.zip")
        let member = folder.lastPathComponent + "/资料/" + sample.lastPathComponent
        try command("/usr/bin/zip", ["-q", "-P", "test-only", archive.path, member])
        let index = try Archives.index(archive)
        XCTAssertTrue(index.encrypted)
        XCTAssertEqual(try index.list().map(\.name), [folder.lastPathComponent])
        XCTAssertThrowsError(try Archives.extract(index, into: output)) { error in
            XCTAssertEqual(error as? ArchiveFailure, .password)
        }
        XCTAssertThrowsError(try Archives.extract(index, into: output, password: "incorrect"))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: output.path), [])
        let result = try Archives.extract(index, into: output, password: "test-only")
        XCTAssertEqual(try Data(contentsOf: result[0].appendingPathComponent(member)), data)
    }

    func testSymlinksOnlyRestoredInsideExtractedTree() throws {
        let link = folder.appendingPathComponent("内部链接")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "空.txt")
        let safe = try Archives.index(Archives.compress([folder]))
        let urls = try Archives.extract(safe, into: output, layout: .contents)
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: urls[0].appendingPathComponent("内部链接").path), "空.txt")
        let extern = folder.appendingPathComponent("外部链接")
        try FileManager.default.createSymbolicLink(atPath: extern.path, withDestinationPath: note.path)
        let unsafe = try Archives.index(Archives.compress([folder]))
        XCTAssertThrowsError(try Archives.extract(unsafe, into: output))
        XCTAssertEqual(try Data(contentsOf: note), Data("中文 Markdown".utf8))
    }

    func testEmptyZip() throws {
        let url = root.appendingPathComponent("empty.zip")
        try (Data([0x50, 0x4b, 0x05, 0x06]) + Data(repeating: 0, count: 18)).write(to: url)
        let index = try Archives.index(url)
        XCTAssertTrue(index.members.isEmpty)
    }

    func testSystemCompressedTarAndSingleGzip() throws {
        let archive = root.appendingPathComponent("compressed.tar.bz2")
        try command("/usr/bin/bsdtar", ["-cjf", archive.path, note.lastPathComponent])
        let index = try Archives.index(archive)
        let result = try Archives.extract(index, into: output)
        XCTAssertEqual(try Data(contentsOf: result[0].appendingPathComponent(note.lastPathComponent)), try Data(contentsOf: note))
        try command("/usr/bin/gzip", ["-k", note.path])
        let gzip = try Archives.index(note.appendingPathExtension("gz"))
        let uncompressed = try Archives.extract(gzip, into: output, layout: .contents)
        XCTAssertEqual(uncompressed.first?.lastPathComponent, note.lastPathComponent)
        XCTAssertEqual(try Data(contentsOf: uncompressed[0]), try Data(contentsOf: note))
    }

    func testCancellationLeavesNoOutput() async throws {
        let sources = [note!, folder!]
        let directory = output!
        let task = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return try Archives.compress(sources, in: directory)
        }
        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {}
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [])
    }

    func testLegacyWindowsChineseZipFilenames() throws {
        let source = root.appendingPathComponent("aaaa.txt")
        try Data("Windows 简体中文".utf8).write(to: source)
        let url = root.appendingPathComponent("GBK.zip")
        try command("/usr/bin/zip", ["-q", "-0", "-X", url.path, "aaaa.txt"])
        var bytes = try Data(contentsOf: url)
        let target = Data([0xd6, 0xd0, 0xce, 0xc4]) + Data(".txt".utf8)
        for _ in 0..<2 {
            let span = try XCTUnwrap(bytes.range(of: Data("aaaa.txt".utf8)))
            bytes.replaceSubrange(span, with: target)
        }
        try bytes.write(to: url)
        let index = try Archives.index(url)
        XCTAssertEqual(index.members.map(\.name), ["中文.txt"])
        let file = try XCTUnwrap(Archives.extract(index, into: output, layout: .contents).first)
        XCTAssertEqual(file.lastPathComponent, "中文.txt")
        XCTAssertEqual(try Data(contentsOf: file), try Data(contentsOf: source))
    }

    func testCorruptMemberCRCDoesNotPublishPartialFiles() throws {
        let source = root.appendingPathComponent("crc.txt")
        let text = Data("Integrity check payload".utf8)
        try text.write(to: source)
        let url = root.appendingPathComponent("broken.zip")
        try command("/usr/bin/zip", ["-q", "-0", "-X", url.path, "crc.txt"])
        var data = try Data(contentsOf: url)
        let span = try XCTUnwrap(data.range(of: text))
        data[span.lowerBound] ^= 0x55
        try data.write(to: url)
        let index = try Archives.index(url)
        XCTAssertThrowsError(try Archives.extract(index, into: output))
        XCTAssertThrowsError(try Archives.preview(index, paths: ["crc.txt"]))
        XCTAssertThrowsError(try Archives.readText(index, path: "crc.txt"))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: output.path), [])
    }

    func testCancellationDuringWriteAndRead() async throws {
        let source = folder!, directory = output!
        let cancel: ArchiveProgressHandler = { _ in withUnsafeCurrentTask { $0?.cancel() } }
        let compression = Task.detached { try Archives.compress([source], in: directory, progress: cancel) }
        do { _ = try await compression.value; XCTFail("Expected cancellation") } catch is CancellationError {}
        let index = try Archives.index(Archives.compress([source]))
        let extraction = Task.detached { try Archives.extract(index, into: directory, progress: cancel) }
        do { _ = try await extraction.value; XCTFail("Expected cancellation") } catch is CancellationError {}
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [])
    }

    func testSystemDittoAndXZTar() throws {
        let zip = root.appendingPathComponent("macOS.zip")
        try command("/usr/bin/ditto", ["-c", "-k", "--keepParent", folder.path, zip.path])
        let tar = root.appendingPathComponent("macOS.tar.xz")
        try command("/usr/bin/bsdtar", ["-cJf", tar.path, folder.lastPathComponent])
        for source in [zip, tar] {
            let index = try Archives.index(source)
            let member = folder.lastPathComponent + "/资料/" + sample.lastPathComponent
            XCTAssertNotNil(index.member(at: member))
            let preview = try Archives.preview(index, paths: [member])
            XCTAssertEqual(try Data(contentsOf: preview.urls[0]), data)
        }
    }

    func testNoExecuteBitForPreviewAndQuarantineInherited() throws {
        let file = root.appendingPathComponent("notes.sh")
        try Data("plain text".utf8).write(to: file)
        XCTAssertEqual(chmod(file.path, 0o755), 0)
        let archive = try Archives.compress([file])
        let attribute = "com.apple.quarantine"
        let value = Data("0081;60000000;FileLaneTests;".utf8)
        let result = value.withUnsafeBytes { setxattr(archive.path, attribute, $0.baseAddress, value.count, 0, 0) }
        XCTAssertEqual(result, 0)
        let index = try Archives.index(archive)
        let preview = try Archives.preview(index, paths: ["notes.sh"])
        let extracted = try Archives.extract(index, into: output, layout: .contents)
        XCTAssertFalse(FileManager.default.isExecutableFile(atPath: preview.urls[0].path))
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: extracted[0].path))
        for url in [preview.urls[0], extracted[0]] {
            var copy = Data(count: value.count)
            let count = copy.withUnsafeMutableBytes { getxattr(url.path, attribute, $0.baseAddress, value.count, 0, 0) }
            XCTAssertEqual(count, value.count)
            XCTAssertEqual(copy, value)
        }
    }

    func testAlreadyGroupedArchiveKeepsOneFolderAndAvoidsCollision() throws {
        let old = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: folder.path)
        let zip = try Archives.compress([folder])
        let index = try Archives.index(zip)
        let target = try XCTUnwrap(Archives.extract(index, into: root).first)
        XCTAssertEqual(target.lastPathComponent, folder.lastPathComponent + " 2")
        XCTAssertEqual(try target.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, old)
        XCTAssertEqual(try Data(contentsOf: target.appendingPathComponent("资料/" + sample.lastPathComponent)), data)
        XCTAssertEqual(try Data(contentsOf: sample), data)
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.appendingPathComponent(folder.lastPathComponent).path))
    }

    func testHidingResourceForksAndDotItemsDoesNotAffectExtraction() throws {
        let resource = folder.appendingPathComponent("._藏品.png")
        let payload = Data("test sidecar".utf8)
        try payload.write(to: resource)
        let hiddenFolder = folder.appendingPathComponent(".info")
        try FileManager.default.createDirectory(at: hiddenFolder, withIntermediateDirectories: false)
        try Data("hidden".utf8).write(to: hiddenFolder.appendingPathComponent("secret.txt"))
        let index = try Archives.index(Archives.compress([folder]))
        let visible = try index.list(in: folder.lastPathComponent, showHidden: false)
        XCTAssertFalse(visible.contains(where: { $0.name.hasPrefix(".") }))
        XCTAssertTrue(try index.list(query: "secret", showHidden: false).isEmpty)
        XCTAssertEqual(try index.list(query: "secret", showHidden: true).count, 1)
        XCTAssertTrue(ArchiveMember("__MACOSX/docs/preview.png", kind: .file).isHidden)
        XCTAssertFalse(ArchiveMember("photos/normal.jpg", kind: .file).isHidden)
        XCTAssertGreaterThanOrEqual(index.hiddenCount, 3)
        let result = try XCTUnwrap(Archives.extract(index, into: output).first)
        XCTAssertEqual(try Data(contentsOf: result.appendingPathComponent(".info/secret.txt")), Data("hidden".utf8))
    }

    func testStagingCleanupDoesNotRemoveAnItemReusingTheSamePath() throws {
        var stage: ArchiveStage? = try ArchiveStage(in: output)
        let old = try XCTUnwrap(stage?.root)
        let moved = output.appendingPathComponent("complete")
        try FileManager.default.moveItem(at: old, to: moved)
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: false)
        let file = old.appendingPathComponent("new")
        try Data("keep".utf8).write(to: file)
        stage = nil
        XCTAssertEqual(try Data(contentsOf: file), Data("keep".utf8))
    }

    func testTextPrefixReadIsBoundedForEveryFormat() throws {
        let large = root.appendingPathComponent("header.txt")
        let prefix = String(repeating: "a", count: TextDocument.previewLimit - 2)
        try Data((prefix + "文件🌳" + String(repeating: "x", count: 2_000_000)).utf8).write(to: large)
        for format in ArchiveFormat.allCases {
            let index = try Archives.index(Archives.compress([large, note], format: format))
            let preview = try Archives.readText(index, path: large.lastPathComponent)
            XCTAssertTrue(preview.truncated)
            XCTAssertEqual(preview.text.utf8.count, prefix.utf8.count)
            XCTAssertEqual(preview.encoding, "UTF-8")
            let short = try Archives.readText(index, path: note.lastPathComponent)
            XCTAssertEqual(short.text, "中文 Markdown")
            XCTAssertFalse(short.truncated)
        }
    }

    func testEncryptedTextReaderChecksThePassword() throws {
        let zip = root.appendingPathComponent("secure.zip")
        try command("/usr/bin/zip", ["-q", "-P", "fixture", zip.path, note.lastPathComponent])
        let index = try Archives.index(zip)
        XCTAssertThrowsError(try Archives.readText(index, path: note.lastPathComponent)) {
            XCTAssertEqual($0 as? ArchiveFailure, .password)
        }
        XCTAssertThrowsError(try Archives.readText(index, path: note.lastPathComponent, password: "mistake"))
        XCTAssertEqual(try Archives.readText(index, path: note.lastPathComponent, password: "fixture").text, "中文 Markdown")
    }

    func testStoredRar4AndRar5Members() throws {
        // Two local, hand-built store-mode records containing hello.txt. No external tool is needed.
        let samples = [
            "UmFyIRoHAM+QcwAADQAAAAAAAACY9nQAgCkAEgAAABIAAAADSUbEswAAoVkUMAkApIEAAGhlbGxvLnR4dFdlbmppYW4gUkFSIHRlc3QuCsQ9ewBABwA=",
            "UmFyIRoHAQDFGjMyAwEAAKu9TcAYAgISBBKkgwJJRsSzAAEJaGVsbG8udHh0V2VuamlhbiBSQVIgdGVzdC4KGbI6NQMFAAA="
        ]
        for (offset, encoded) in samples.enumerated() {
            let url = root.appendingPathComponent("stored-\(offset + 4).RAR")
            try XCTUnwrap(Data(base64Encoded: encoded)).write(to: url)
            let index = try Archives.index(url)
            XCTAssertEqual(try index.list().map(\.name), ["hello.txt"])
            XCTAssertEqual(try Archives.readText(index, path: "hello.txt").text, "Wenjian RAR test.\n")
            let folder = try XCTUnwrap(Archives.extract(index, into: output).first)
            XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("hello.txt"), encoding: .utf8), "Wenjian RAR test.\n")
        }
    }

    func testNestedPackageRetainsOnlyInnerPreview() throws {
        let child = try Archives.compress([note])
        let parent = try Archives.compress([child], format: .tarGzip)
        let outer = try Archives.index(parent)
        var preview: ArchivePreview? = try Archives.preview(outer, paths: [child.lastPathComponent])
        let innerURL = try XCTUnwrap(preview?.urls.first)
        let inner = try Archives.index(innerURL)
        XCTAssertEqual(try Archives.readText(inner, path: note.lastPathComponent).text, "中文 Markdown")
        preview = nil
        XCTAssertFalse(FileManager.default.fileExists(atPath: innerURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: child.path))
    }
}
