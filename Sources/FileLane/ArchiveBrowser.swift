import AppKit
import SwiftUI
import FileLaneCore

/// Package locations are virtual. This model never puts them in a filesystem
/// pane, hands them to Launch Services, or watches them as local directories.
@Observable @MainActor
final class ArchiveBrowser: SortableListing {
    let workspace: Workspace
    let url: URL
    let beside: URL
    let job = ArchiveJob()
    @ObservationIgnored weak var window: ArchiveWindow?
    @ObservationIgnored private var storage: ArchivePreview?
    @ObservationIgnored private var password: String?
    @ObservationIgnored private var listing: Task<Void, Never>?
    @ObservationIgnored private var closed = false
    private(set) var index: ArchiveIndex?
    private(set) var items = [FileItem]()
    private(set) var folder = ""
    private(set) var history = [String]()
    private(set) var future = [String]()
    private(set) var error: String?
    private(set) var loading = false
    private(set) var ordering = FileOrder()
    var availableKeys: [SortKey] { SortKey.allCases.filter(\.availableInArchive) }
    private(set) var showHidden: Bool
    private(set) var written = [URL]()
    var selection = Set<URL>()
    var query = "" { didSet { if oldValue != query { list(delay: true) } } }
    var focusToken = 0
    var searchToken = 0

    init(workspace: Workspace, url: URL, beside directory: URL? = nil, storage: ArchivePreview? = nil) {
        self.workspace = workspace
        self.showHidden = workspace.pane.hidden
        self.url = url
        self.beside = directory ?? url.deletingLastPathComponent()
        self.storage = storage
    }

    var searching: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var selected: [ArchiveMember] {
        guard let index, !selection.isEmpty else { return [] }
        if selection.count == 1, let id = selection.first, let member = index.member(for: id) { return [member] }
        return items.compactMap { selection.contains($0.url) ? index.member(for: $0.url) : nil }
    }
    var canPreview: Bool {
        guard let index, !selection.isEmpty else { return false }
        return selection.allSatisfy { index.member(for: $0)?.kind == .file }
    }

    func close() {
        closed = true
        listing?.cancel()
        job.cancel()
        storage = nil
        password = nil
        index = nil
        items = []
    }

    func reload() {
        guard !job.running, !closed else { return }
        listing?.cancel()
        error = nil
        index = nil
        items = []
        selection = []
        loading = false
        let url = url, storage = storage
        job.start(tr("正在读取压缩包"), file: url, password: password) { key, progress in
            defer { withExtendedLifetime(storage) {} }
            return try Archives.index(url, password: key, progress: progress)
        } success: { [weak self] source, key in
            guard let self, !closed else { return }
            password = key
            index = source
            history = []
            future = []
            if source.member(at: folder)?.isDirectory != true { folder = "" }
            list(focus: true)
        } failure: { [weak self] reason in
            self?.error = reason is CancellationError ? tr("已取消读取压缩包") : reason.localizedDescription
        }
    }

    private func list(selecting: Set<URL> = [], delay: Bool = false, focus: Bool = false) {
        listing?.cancel()
        guard let index, !closed else { return }
        let folder = folder, query = query, order = ordering, showHidden = showHidden
        loading = true
        items = []
        selection = []
        listing = Task { [weak self] in
            do {
                if delay { try await Task.sleep(for: .milliseconds(140)) }
                let scan = Task.detached(priority: .userInitiated) {
                    try index.list(in: folder, query: query, sort: order.key, ascending: order.ascending,
                                   showHidden: showHidden, foldersFirst: order.foldersFirst)
                }
                let scanned = try await withTaskCancellationHandler {
                    try await scan.value
                } onCancel: { scan.cancel() }
                guard let self, !Task.isCancelled else { return }
                let rows = try await reconcile(scanned, sortedBy: order)
                try Task.checkCancellation()
                items = rows
                selection = selecting.isEmpty ? [] : selecting.intersection(rows.lazy.map(\.url))
                loading = false
                if focus { focusToken += 1 }
            } catch {
                guard let self, !Task.isCancelled else { return }
                loading = false
                self.error = error.localizedDescription
            }
        }
    }

    func applyOrder(_ value: FileOrder) {
        guard value.key.availableInArchive, value != ordering else { return }
        ordering = value
        guard !loading, !items.isEmpty else { return }
        loading = true
        listing = Task { [weak self] in
            guard let self else { return }
            defer { if !Task.isCancelled { self.loading = false } }
            do {
                let rows = try await reconcile(items, sortedBy: nil)
                try Task.checkCancellation()
                items = rows
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    func refreshLanguage() {
        if index != nil && sort == .kind { list(selecting: selection) }
    }

    func toggleHidden() {
        showHidden.toggle()
        if !showHidden, let index {
            history.removeAll { index.member(at: $0)?.isHidden == true }
            future.removeAll { index.member(at: $0)?.isHidden == true }
            while let current = index.member(at: folder), current.isHidden { folder = current.parent }
        }
        list(selecting: selection, focus: true)
    }

    func go(_ path: String) {
        guard path.isEmpty || index?.member(at: path)?.isDirectory == true else { return }
        if folder != path {
            history.append(folder)
            if history.count > 150 { history.removeFirst() }
            future = []
        }
        enter(path)
    }

    private func enter(_ path: String) {
        let old = index?.member(at: folder)
        folder = path
        query = ""
        if let old, old.parent == path { list(selecting: [old.url], focus: true) }
        else { list(focus: true) }
    }

    func up() { if let current = index?.member(at: folder) { go(current.parent) } }
    func back() {
        guard let previous = history.popLast() else { return }
        future.append(folder)
        enter(previous)
    }
    func forward() {
        guard let next = future.popLast() else { return }
        history.append(folder)
        enter(next)
    }

    func openSelection() { if let member = selected.first { open(member) } }
    func openRow(_ item: FileItem) { if let member = index?.member(for: item.url) { open(member) } }

    private func open(_ member: ArchiveMember) {
        if member.isDirectory { go(member.path); return }
        guard member.kind == .file else {
            workspace.showError(tr("压缩包中的链接和特殊项目不能直接预览。"))
            return
        }
        materialize([member.path], nested: Archives.supports(member.url))
    }

    func quickLook() {
        if window?.dismissPreview() == true { return }
        let files = selected.filter { $0.kind == .file }
        guard !files.isEmpty else {
            if let member = selected.first, member.isDirectory, selection.count == 1 { go(member.path) }
            else { NSSound.beep() }
            return
        }
        materialize(files.map(\.path), nested: false)
    }

    private enum PreviewContent: Sendable {
        case text(URL, TextDocument)
        case files(ArchivePreview)
    }

    private func materialize(_ paths: [String], nested: Bool) {
        guard let index, !job.running, !closed else { return }
        let storage = storage
        job.start(nested ? tr("正在打开内层压缩包") : tr("正在准备预览"), file: url, password: password) { key, progress in
            defer { withExtendedLifetime(storage) {} }
            if !nested, paths.count == 1, let path = paths.first,
               let file = index.member(at: path), TextDocument.supports(file.url) {
                let doc = try Archives.readText(index, path: path, password: key, progress: progress)
                return PreviewContent.text(file.url, doc)
            }
            return PreviewContent.files(try Archives.preview(index, paths: paths, password: key, progress: progress))
        } success: { [weak self] preview, key in
            guard let self, !closed else { return }
            password = key
            switch preview {
            case let .text(url, doc): window?.presentText(url, document: doc)
            case let .files(files):
                if nested, let url = files.urls.first {
                    workspace.browseArchive(url, storage: files, beside: beside)
                } else {
                    window?.presentPreview(files.urls, storage: files)
                }
            }
        } failure: { [weak self] reason in
            guard let self, !closed, !(reason is CancellationError) else { return }
            workspace.showError(reason.localizedDescription)
        }
    }

    func extract(selectedOnly: Bool = false, choose: Bool = true, layout: ExtractionLayout = .contents) {
        guard let index, !job.running, !workspace.archiveJob.running else { return }
        let paths = selectedOnly ? selected.map(\.path) : nil
        guard paths?.isEmpty != true else { return }
        guard let destination = choose ? workspace.destinationFolder(for: beside, selected: selectedOnly) : beside else { return }
        written = []
        workspace.unpack(url, into: destination, layout: layout, index: index, selecting: paths,
                         relativeTo: selectedOnly ? folder : "", password: password, storage: storage) { [weak self] urls, key in
            guard let self, !closed else { return }
            written = urls
            password = key
        }
    }

    func showResults() {
        workspace.revealArchiveOutput(written)
    }

    func copyNames(paths: Bool) {
        let lines = selected.map { paths ? $0.path : $0.name }
        workspace.copyText(lines, confirmation: paths ? tr("已复制包内路径") : tr("已复制名称"))
    }

    func menu() -> NSMenu {
        let menu = NSMenu()
        let values = selected
        if values.count == 1, let member = values.first,
           member.isDirectory || (member.kind == .file && Archives.supports(member.url)) {
            menu.add(member.isDirectory ? tr("打开文件夹") : tr("浏览压缩包"), icon: member.isDirectory ? "folder" : "doc.zipper") {
                self.open(member)
            }
        }
        if canPreview { menu.add(tr("快速查看"), icon: "eye", quickLook) }
        if !values.isEmpty {
            workspace.command(menu, .extractSelection, icon: "arrow.down.to.line") { self.extract(selectedOnly: true) }
            menu.add(tr("提取到压缩包所在位置"), icon: "folder") { self.extract(selectedOnly: true, choose: false) }
            menu.addItem(.separator())
            menu.add(tr("复制名称"), icon: "textformat") { self.copyNames(paths: false) }
            menu.add(tr("复制包内路径"), icon: "link") { self.copyNames(paths: true) }
            menu.addItem(.separator())
        }
        menu.add(tr("解压全部…"), icon: "archivebox") { self.extract() }
        menu.add(tr("解压到同名文件夹"), icon: "folder.badge.plus") { self.extract(choose: false, layout: .folder) }
        menu.add(tr("解压到此处"), icon: "arrow.down.to.line") { self.extract(choose: false) }
        menu.addItem(.separator())
        if values.isEmpty { workspace.addSorting(to: menu, fixed: self) }
        menu.add(showHidden ? tr("不显示隐藏文件") : tr("显示隐藏文件"), icon: "eye.slash", toggleHidden)
        return menu
    }
}

final class ArchiveWindow: PreviewHostWindow, NSWindowDelegate {
    let browser: ArchiveBrowser

    init(_ browser: ArchiveBrowser) {
        self.browser = browser
        super.init(contentRect: NSRect(x: 0, y: 0, width: 920, height: 585),
                   styleMask: [.titled, .resizable, .closable, .miniaturizable], backing: .buffered, defer: false)
        browser.window = self
        title = browser.url.lastPathComponent
        isReleasedWhenClosed = false
        tabbingMode = .disallowed
        contentMinSize = NSSize(width: 670, height: 355)
        titlebarSeparatorStyle = .none
        let host = NSHostingView(rootView: LocalizedContent(workspace: browser.workspace) { ArchiveBrowserView(browser: browser) })
        host.sizingOptions = []
        contentView = host
        delegate = self
        center()
        if let prior = NSApp.keyWindow as? ArchiveWindow {
            _ = cascadeTopLeft(from: NSPoint(x: prior.frame.minX + 22, y: prior.frame.maxY - 22))
        }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        if firstResponder == nil || firstResponder === self { browser.focusToken += 1 }
    }

    func windowWillClose(_ notification: Notification) {
        dismissPreview()
        browser.close()
        browser.workspace.archiveWindows[browser.url] = nil
    }
}
