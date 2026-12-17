import AppKit
import SwiftUI
import FileLaneCore

/// A single cancellable stream of archive work. Progress is throttled by the
/// codec, and the attempt number keeps late updates out of the next job.
@MainActor @Observable
final class ArchiveJob {
    private(set) var title: String?
    private(set) var progress: ArchiveProgress?
    private(set) var cancelling = false
    var running: Bool { title != nil }
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var generation = 0

    func cancel() {
        guard running else { return }
        cancelling = true
        task?.cancel()
    }

    func start<Value: Sendable>(_ label: String, file: URL, password: String? = nil,
                                operation: @escaping @Sendable (String?, @escaping ArchiveProgressHandler) throws -> Value,
                                success: @escaping (Value, String?) -> Void,
                                failure: @escaping (Error) -> Void) {
        guard !running else { return }
        title = label
        cancelling = false
        progress = nil
        task = Task {
            var key = password
            while true {
                generation += 1
                let attempt = generation
                let passphrase = key
                let report: ArchiveProgressHandler = { [self] step in
                    Task { @MainActor [weak self] in
                        guard let self, generation == attempt, running else { return }
                        progress = step
                    }
                }
                let work = Task.detached(priority: .userInitiated) { try operation(passphrase, report) }
                do {
                    let result = try await withTaskCancellationHandler {
                        try await work.value
                    } onCancel: { work.cancel() }
                    // Once a finished output was published, cancellation can no longer undo it.
                    finish()
                    success(result, key)
                    return
                } catch {
                    if case ArchiveFailure.password = error, !Task.isCancelled,
                       let next = requestPassword(file, retry: key != nil) {
                        key = next
                        progress = nil
                        continue
                    }
                    finish()
                    if case ArchiveFailure.password = error { failure(CancellationError()) }
                    else { failure(error) }
                    return
                }
            }
        }
    }

    private func finish() {
        generation += 1
        task = nil
        title = nil
        progress = nil
        cancelling = false
    }

    private func requestPassword(_ url: URL, retry: Bool) -> String? {
        let alert = NSAlert()
        alert.messageText = retry ? tr("密码不正确，请重试") : tr("需要压缩包密码")
        alert.informativeText = tr("“%@”中的内容已加密。密码仅在本次打开期间保留。", url.lastPathComponent)
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 295, height: 25))
        field.placeholderString = tr("输入密码")
        alert.accessoryView = field
        alert.addButton(withTitle: tr("继续"))
        alert.addButton(withTitle: tr("取消")).keyEquivalent = "\u{1b}"
        alert.window.initialFirstResponder = field
        return alert.runModal() == .alertFirstButtonReturn ? field.stringValue : nil
    }
}

struct ArchiveProgressView: View {
    let job: ArchiveJob
    var body: some View {
        HStack(spacing: 13) {
            ProgressView().controlSize(.small)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(job.cancelling ? tr("正在取消…") : job.title ?? "").fontWeight(.medium)
                    if let p = job.progress {
                        Spacer()
                        if let total = p.total { Text(tr("%@ / %@", p.completed, itemCount(total))) }
                        else { Text(itemCount(p.completed)) }
                        if p.bytes > 0 { Text(fileBytes(p.bytes)) }
                    }
                }.font(.callout).monospacedDigit()
                if let p = job.progress {
                    Text(p.name).lineLimit(1).truncationMode(.middle).font(.caption).foregroundStyle(.secondary)
                }
            }.frame(width: 280, alignment: .leading)
            Button(tr("取消")) { job.cancel() }.disabled(job.cancelling).controlSize(.small)
        }
        .padding(.horizontal, 17).padding(.vertical, 12).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .shadow(color: .black.opacity(0.15), radius: 9, y: 2)
        .padding(.bottom, 44)
    }
}

extension FileItem {
    var isArchive: Bool { !isDirectory && !isSymlink && Archives.supports(url) }
}

extension Workspace {
    func browseArchive(_ url: URL, storage: ArchivePreview? = nil, beside directory: URL? = nil) {
        if let window = archiveWindows[url] {
            window.makeKeyAndOrderFront(nil)
            return
        }
        let browser = ArchiveBrowser(workspace: self, url: url, beside: directory, storage: storage)
        let window = ArchiveWindow(browser)
        archiveWindows[url] = window
        window.makeKeyAndOrderFront(nil)
        browser.reload()
    }

    func archiveCommands(_ menu: NSMenu, items: [FileItem]) {
        let urls = items.map(\.url)
        guard let first = urls.first else { return }
        if items.count == 1, items[0].isArchive {
            menu.add(tr("解压到同名文件夹"), icon: "folder.badge.plus") { self.unpack(first) }
            menu.add(tr("解压到此处"), icon: "arrow.down.to.line") { self.unpack(first, layout: .contents) }
            command(menu, .extract, icon: "folder") { self.chooseExtraction(first) }
        } else if items.count > 1, items.allSatisfy(\.isArchive) {
            menu.add(tr("分别解压到同名文件夹"), icon: "folder.badge.plus") { self.unpackEach(urls) }
        }
        command(menu, .compress, icon: "doc.zipper") { self.compress(urls) }
        menu.group(tr("更多压缩选项")) { sub in
            for format in ArchiveFormat.allCases where format != .zip {
                sub.add(tr("压缩为 %@", format.title)) { self.compress(urls, format: format) }
            }
            sub.addItem(.separator())
            sub.add(tr("压缩到…")) { self.chooseCompression(urls) }
        }
    }

    func chooseCompression(_ urls: [URL], format: ArchiveFormat = .zip) {
        guard let first = urls.first else { return }
        // Choose a directory so the system never asks to replace an existing
        // output. The same no-overwrite policy applies to every destination.
        let dialog = NSOpenPanel()
        dialog.title = tr("压缩到")
        dialog.prompt = tr("压缩")
        dialog.directoryURL = first.deletingLastPathComponent()
        dialog.canCreateDirectories = true
        dialog.canChooseDirectories = true
        dialog.canChooseFiles = false
        dialog.message = tr("选择存放压缩包的文件夹。扩展名自动添加，同名文件自动编号。")
        let name = NSTextField(string: urls.count == 1 ? first.lastPathComponent : tr("归档"))
        name.setAccessibilityLabel(tr("压缩包名称"))
        name.widthAnchor.constraint(equalToConstant: 235).isActive = true
        let formats = ArchiveFormat.allCases
        let picker = NSSegmentedControl(labels: formats.map(\.title), trackingMode: .selectOne, target: nil, action: nil)
        picker.setAccessibilityLabel(tr("压缩格式"))
        picker.selectedSegment = formats.firstIndex(of: format) ?? 0
        let options = NSStackView(views: [NSTextField(labelWithString: tr("名称")), name,
                                          NSTextField(labelWithString: tr("格式")), picker])
        options.edgeInsets = NSEdgeInsets(top: 8, left: 18, bottom: 8, right: 18)
        options.spacing = 10
        options.alignment = .centerY
        options.frame.size = options.fittingSize
        dialog.accessoryView = options
        dialog.isAccessoryViewDisclosed = true
        guard dialog.runModal() == .OK, let target = dialog.url else { return }
        guard !name.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            showError(tr("请输入压缩包名称。"))
            return
        }
        let chosen = formats.indices.contains(picker.selectedSegment) ? formats[picker.selectedSegment] : format
        compress(urls, format: chosen, directory: target, name: name.stringValue)
    }

    func compress(_ urls: [URL], format: ArchiveFormat = .zip, directory: URL? = nil, name: String? = nil) {
        guard let first = urls.first, canStartArchive() else { return }
        if directory == nil, urls.contains(where: { $0.deletingLastPathComponent() != first.deletingLastPathComponent() }) {
            chooseCompression(urls, format: format)
            return
        }
        let destination = directory ?? first.deletingLastPathComponent()
        archiveJob.start(tr("正在压缩为 %@", format.title), file: first) { _, progress in
            [try Archives.compress(urls, format: format, in: destination, name: name, progress: progress)]
        } success: { results, _ in
            self.didWriteArchive(results, into: destination, action: tr("已压缩"))
        } failure: { self.archiveError($0) }
    }

    func destinationFolder(for initial: URL, selected: Bool = false) -> URL? {
        let dialog = NSOpenPanel()
        dialog.title = selected ? tr("提取所选项目") : tr("解压到")
        dialog.prompt = selected ? tr("提取") : tr("解压")
        dialog.message = tr("将内容直接写入所选文件夹，同名项目自动编号。")
        dialog.canCreateDirectories = true
        dialog.canChooseDirectories = true
        dialog.canChooseFiles = false
        dialog.directoryURL = initial
        return dialog.runModal() == .OK ? dialog.url : nil
    }

    func chooseExtraction(_ url: URL) {
        guard let directory = destinationFolder(for: url.deletingLastPathComponent()) else { return }
        unpack(url, into: directory, layout: .contents)
    }

    func unpack(_ url: URL, into directory: URL? = nil, layout: ExtractionLayout = .folder,
                index: ArchiveIndex? = nil, selecting paths: [String]? = nil, relativeTo folder: String = "",
                password: String? = nil, storage: ArchivePreview? = nil,
                completion: (([URL], String?) -> Void)? = nil) {
        guard canStartArchive() else { return }
        let destination = directory ?? url.deletingLastPathComponent()
        archiveJob.start(paths == nil ? tr("正在解压") : tr("正在提取所选项目"), file: url, password: password) { key, progress in
            // A nested package can outlive its browser window during extraction.
            defer { withExtendedLifetime(storage) {} }
            let source = try index ?? Archives.index(url, password: key, progress: progress)
            return try Archives.extract(source, into: destination, layout: layout, selecting: paths,
                                        relativeTo: folder, password: key, progress: progress)
        } success: { results, key in
            self.didWriteArchive(results, into: destination, action: paths == nil ? tr("已解压") : tr("已提取"))
            completion?(results, key)
        } failure: { self.archiveError($0) }
    }

    /// Each package is a separate transaction, including its own password retries.
    private func unpackEach(_ urls: [URL], at i: Int = 0) {
        guard i < urls.count else { speak(tr("已解压 %@ 个压缩包", urls.count)); return }
        unpack(urls[i]) { _, _ in self.unpackEach(urls, at: i + 1) }
    }

    private func canStartArchive() -> Bool {
        guard !archiveJob.running, busy == nil else { speak(tr("请等待当前操作完成")); return false }
        return true
    }

    private func didWriteArchive(_ urls: [URL], into destination: URL, action: String) {
        for p in tab.panes where p.directory.asFolder == destination.asFolder || p.searching {
            p.load(selecting: urls)
        }
        let label = urls.count == 1 ? urls[0].lastPathComponent : itemCount(urls.count)
        let visible = pane.directory.asFolder == destination.asFolder && !pane.searching && pane.layout != .photos
        speak("\(action) · \(label)", reveal: visible ? [] : urls)
    }

    func revealArchiveOutput(_ urls: [URL]) {
        guard let parent = urls.first?.deletingLastPathComponent() else { return }
        window?.makeKeyAndOrderFront(nil)
        pane.go(parent, selecting: urls)
        if pane.layout == .photos { pane.setLayout(.details) }
        message = nil
        recentOutput = []
    }

    private func archiveError(_ error: Error) {
        if error is CancellationError { speak(tr("操作已取消")) }
        else { showError(error.localizedDescription) }
    }
}
