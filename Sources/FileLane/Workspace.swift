import AppKit
import Observation
import FileLaneCore

@Observable @MainActor
final class Workspace {
    let defaults: UserDefaults
    let keyboard: KeyboardSettings
    let desktop: DesktopController
    let hotKeys: GlobalHotKeys
    let folderAssociation: FolderAssociation
    let navigation: SidebarModel
    var defaultOrder: FileOrder {
        didSet {
            guard defaultOrder != oldValue else { return }
            defaultOrder.save(to: defaults)
            desktop.pane.inheritOrder(defaultOrder)
            for pane in tabs.flatMap(\.panes) { pane.inheritOrder(defaultOrder) }
        }
    }
    var inspectorWidth: CGFloat? {
        didSet {
            if let inspectorWidth { defaults.set(Double(inspectorWidth), forKey: "inspectorWidth") }
            else { defaults.removeObject(forKey: "inspectorWidth") }
        }
    }
    private(set) var language: AppLanguage
    static let themes = ["跟随系统", "浅色", "深色"]
    private(set) var theme = "跟随系统"
    @ObservationIgnored var settingsWindow: SettingsWindow?
    var tabs: [BrowserTab]
    var tab: BrowserTab
    var pane: Pane { tab.active }
    var sidebar: Bool {
        get { navigation.isVisible }
        set { navigation.isVisible = newValue }
    }
    var inspector: Bool { didSet { defaults.set(inspector, forKey: "inspector") } }
    var favorites: [URL] {
        didSet {
            defaults.set(favorites.map(\.path), forKey: "favorites")
            navigation.tree.removeMissingRoots(favorites, from: .favorites)
        }
    }
    var volumes: [URL] { navigation.volumes.items.map(\.url) }
    var shelf = [URL]()
    var searchToken = 0
    var locationToken = 0
    let archiveJob = ArchiveJob()
    @ObservationIgnored var archiveWindows = [URL: ArchiveWindow]()
    var busy: String?
    var message: String?
    var recentOutput: [URL] = []
    @ObservationIgnored private var dismissMessage: Task<Void, Never>?
    @ObservationIgnored private var cutChange: Int?
    @ObservationIgnored weak var window: BrowserWindow?

    init(start: URL, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        keyboard = KeyboardSettings(defaults: defaults)
        desktop = DesktopController(defaults: defaults)
        hotKeys = GlobalHotKeys(defaults: defaults)
        navigation = SidebarModel(defaults: defaults)
        folderAssociation = FolderAssociation(defaults: defaults, client: .system)
        defaultOrder = FileOrder.load(from: defaults)
        inspectorWidth = (defaults.object(forKey: "inspectorWidth") as? Double).map { CGFloat($0) }
        language = AppLanguage(rawValue: defaults.string(forKey: "language") ?? "") ?? .system
        let initial = BrowserTab(start, defaults: defaults)
        tabs = [initial]
        tab = initial
        favorites = FavoritePosition.unique((defaults.stringArray(forKey: "favorites") ?? [])
            .filter { $0.hasPrefix("/") }.map { URL(fileURLWithPath: $0, isDirectory: true) })
        inspector = defaults.object(forKey: "inspector") as? Bool ?? true
        keyboard.didChange = { [weak self] in
            self?.hotKeys.refresh()
            self?.rebuildMenu()
        }
    }

    var roomForInspector: Bool {
        let width = window?.frame.width ?? 1250
        let sidebarWidth = sidebar ? SidebarSizing.width(navigation.width, window: width, split: tab.second != nil) : 0
        return width - sidebarWidth >= InspectorSizing.requiredRoom(split: tab.second != nil)
    }

    func toggleInspector() {
        if roomForInspector { inspector.toggle(); return }
        guard let window else { return }
        let screen = window.screen?.visibleFrame ?? window.frame
        let required = InspectorSizing.requiredRoom(split: tab.second != nil)
        let needed = required + (sidebar ? SidebarSizing.width(navigation.width, window: screen.width, split: tab.second != nil) : 0)
        if !window.styleMask.contains(.fullScreen) && screen.width >= needed {
            var frame = window.frame
            frame.size.width = needed
            frame.origin.x = min(frame.origin.x, screen.maxX - needed)
            window.setFrame(frame, display: true, animate: true)
            inspector = true
        } else if window.frame.width >= required {
            sidebar = false
            inspector = true
        } else {
            speak(tr("请先关闭双栏或加宽窗口"))
        }
    }

    func setLanguage(_ value: AppLanguage) {
        guard language != value else { return }
        AppLanguage.active = value
        language = value
        defaults.set(value.rawValue, forKey: "language")
        window?.title = tr("FileLane")
        desktop.refreshLanguage()
        settingsWindow?.title = tr("设置")
        for pane in tab.panes { pane.refreshLanguage() }
        for archive in archiveWindows.values { archive.browser.refreshLanguage() }
        for reader in NSApp.windows.compactMap({ $0 as? TextPreviewWindow }) { reader.refreshLanguage() }
        rebuildMenu()
    }

    func applyTheme(_ theme: String, save: Bool = true) {
        self.theme = theme
        if save { defaults.set(theme, forKey: "theme") }
        switch theme {
        case "浅色": NSApp.appearance = NSAppearance(named: .aqua)
        case "深色": NSApp.appearance = NSAppearance(named: .darkAqua)
        default: NSApp.appearance = nil
        }
    }

    func refreshVolumes() {
        navigation.volumes.refresh()
    }

    func select(_ target: BrowserTab) {
        tab = target
        pane.focusToken += 1
    }

    func newTab(_ url: URL? = nil) {
        let next = BrowserTab(url ?? pane.directory, defaults: defaults)
        tabs.append(next)
        select(next)
        sidebar = true
        navigation.show(.tabs)
    }

    func close(_ target: BrowserTab) {
        guard let i = tabs.firstIndex(where: { $0 === target }) else { return }
        guard tabs.count > 1 else { window?.performClose(nil); return }
        tabs.remove(at: i)
        if tab === target { select(tabs[min(i, tabs.count - 1)]) }
    }

    func cycle(_ delta: Int) {
        guard let i = tabs.firstIndex(where: { $0 === tab }) else { return }
        select(tabs[(i + delta + tabs.count) % tabs.count])
    }

    func toggleFavorite(_ url: URL) {
        if favorites.contains(where: { $0.path == url.path }) {
            favorites.removeAll { $0.path == url.path }
        } else {
            insertFavorites([url], at: .end)
        }
    }

    func toggleHidden() {
        let hidden = !pane.hidden
        defaults.set(hidden, forKey: "hidden")
        tabs.flatMap(\.panes).forEach { $0.hidden = hidden }
        navigation.tree.reload(hidden: hidden)
    }

    func open(_ item: FileItem) {
        if item.isDirectory { pane.go(item.url) }
        else if item.isArchive { browseArchive(item.url) }
        else if !NSWorkspace.shared.open(item.url) { showError(tr("无法打开“%@”。", item.name)) }
    }

    func visit(_ input: String) {
        let current = pane
        let path = (input as NSString).expandingTildeInPath
        guard !path.isEmpty else { return }
        let url = URL(fileURLWithPath: path, isDirectory: false, relativeTo: current.directory).standardizedFileURL
        Task {
            let kind = await Task.detached {
                var dir: ObjCBool = false
                guard FileManager.default.fileExists(atPath: url.path, isDirectory: &dir) else { return -1 }
                return dir.boolValue ? 1 : 0
            }.value
            switch kind {
            case 1: current.go(url)
            case 0: current.go(url.deletingLastPathComponent(), selecting: [url])
            default: showError(tr("找不到该路径，或没有访问权限。\n%@", url.path))
            }
        }
    }

    func chooseFolder() {
        let dialog = NSOpenPanel()
        dialog.canChooseFiles = false
        dialog.canChooseDirectories = true
        dialog.directoryURL = pane.directory
        dialog.prompt = tr("打开")
        if dialog.runModal() == .OK, let url = dialog.url { pane.go(url) }
    }

    func speak(_ text: String, reveal urls: [URL] = []) {
        dismissMessage?.cancel()
        recentOutput = urls
        message = text
        dismissMessage = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(urls.isEmpty ? 2.4 : 6)) } catch { return }
            self?.message = nil
            self?.recentOutput = []
        }
    }

    func showError(_ body: String) {
        let alert = NSAlert()
        alert.messageText = tr("未能完成操作")
        alert.informativeText = body
        alert.addButton(withTitle: tr("知道了"))
        alert.runModal()
    }

    func run(_ title: String, target: Pane, action: @escaping @Sendable () throws -> [URL],
             success: (() -> Void)? = nil) {
        guard busy == nil, !archiveJob.running else { speak(tr("请等待当前操作完成")); return }
        busy = title
        let path = target.directory
        Task {
            let result = await Task.detached(priority: .userInitiated) { Result { try action() } }.value
            busy = nil
            for p in tab.panes where p !== target { p.load() }
            switch result {
            case .success(let urls):
                success?()
                if target.directory == path { target.load(selecting: urls) }
                speak(tr("%@完成 · %@", title, itemCount(urls.count)))
            case .failure(let error):
                target.load()
                showError(error.localizedDescription)
            }
        }
    }

    func create(folder: Bool, in target: Pane? = nil) {
        let pane = target ?? self.pane
        guard !pane.globalSearch else { speak(tr("请先退出整机搜索，再新建项目")); return }
        let directory = pane.directory
        let title = folder ? tr("新建文件夹") : tr("新建文件")
        guard let name = ask(title, initial: folder ? tr("未命名文件夹") : tr("未命名.txt"), confirm: tr("创建")) else { return }
        run(title, target: pane) {
            [try folder ? FileOperations.createFolder(in: directory, name: name)
                        : FileOperations.createFile(in: directory, name: name)]
        }
    }

    func rename(in target: Pane? = nil) {
        let pane = target ?? self.pane
        let urls = pane.paths
        guard let first = urls.first else { return }
        if urls.count == 1 {
            guard let name = ask(tr("重命名"), initial: first.lastPathComponent, confirm: tr("重命名")),
                  name != first.lastPathComponent else { return }
            run(tr("重命名"), target: pane) { [try FileOperations.rename(first, to: name)] }
        } else {
            guard let prefix = ask(tr("批量重命名 %@ 项", urls.count), initial: tr("文件-"), confirm: tr("预览"),
                                   detail: tr("输入前缀，将按当前顺序从 001 开始编号并保留扩展名。")) else { return }
            let names = FileOperations.numberedNames(urls, prefix: prefix)
            let preview = zip(urls, names).prefix(8).map { "\($0.lastPathComponent)    →    \($1)" }.joined(separator: "\n")
            guard confirm(tr("重命名 %@ 项？", urls.count), preview + (urls.count > 8 ? "\n…" : ""), tr("重命名")) else { return }
            run(tr("批量重命名"), target: pane) { try FileOperations.batchRename(urls, to: names) }
        }
    }

    func trash(in target: Pane? = nil) {
        let pane = target ?? self.pane
        let urls = pane.paths
        guard let first = urls.first else { return }
        let what = urls.count == 1 ? "“\(first.lastPathComponent)”" : tr("这 %@ 项", urls.count)
        guard confirm(tr("将%@移到废纸篓？", what), tr("你可以从废纸篓中恢复这些项目。"), tr("移到废纸篓"), destructive: true) else { return }
        run(tr("移到废纸篓"), target: pane) { try FileOperations.trash(urls) }
    }

    func transfer(_ urls: [URL], to target: Pane, move: Bool, success: (() -> Void)? = nil) {
        guard !urls.isEmpty else { return }
        guard !target.globalSearch else { speak(tr("请先将目标栏切换到文件夹")); return }
        let destination = target.directory
        run(move ? tr("移动") : tr("复制"), target: target, action: {
            try FileOperations.transfer(urls, to: destination, move: move)
        }, success: success)
    }

    func copyPaths() {
        guard !pane.globalSearch || !pane.selection.isEmpty else { speak(tr("请先选择搜索结果")); return }
        let paths = pane.selection.isEmpty ? [pane.directory] : pane.paths
        copyText(paths.map(\.path), confirmation: tr("已复制路径"))
    }

    func copy(cut: Bool, from source: Pane? = nil) {
        let urls = (source ?? pane).paths
        guard !urls.isEmpty else { return }
        let board = NSPasteboard.general
        board.clearContents()
        guard board.writeObjects(urls as [NSURL]) else { return }
        cutChange = cut ? board.changeCount : nil
        speak(cut ? tr("已剪切 %@，在 FileLane 中粘贴以移动", itemCount(urls.count)) : tr("已复制 %@", itemCount(urls.count)))
    }

    func paste(forceMove: Bool = false, into destination: Pane? = nil) {
        let board = NSPasteboard.general
        guard let urls = board.readObjects(forClasses: [NSURL.self],
                                          options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty
        else { speak(tr("剪贴板中没有文件")); return }
        let change = board.changeCount
        let move = forceMove || change == cutChange
        transfer(urls, to: destination ?? pane, move: move) {
            if move && board.changeCount == change { board.clearContents() }
        }
    }

    func collect() {
        var seen = Set(shelf)
        for url in pane.paths where seen.insert(url).inserted { shelf.append(url) }
        speak(tr("暂存架中有 %@", itemCount(shelf.count)))
    }

    private func ask(_ title: String, initial: String, confirm: String, detail: String = "") -> String? {
        let dialog = NSAlert()
        dialog.messageText = title
        dialog.informativeText = detail
        let field = NSTextField(string: initial)
        field.frame = NSRect(x: 0, y: 0, width: 320, height: 25)
        dialog.accessoryView = field
        dialog.addButton(withTitle: confirm)
        dialog.addButton(withTitle: tr("取消"))
        dialog.window.initialFirstResponder = field
        field.selectText(nil)
        if let editor = field.currentEditor() {
            editor.selectedRange = NSRange(location: 0, length: ((initial as NSString).deletingPathExtension as NSString).length)
        }
        return dialog.runModal() == .alertFirstButtonReturn ? field.stringValue : nil
    }

    private func confirm(_ title: String, _ detail: String, _ button: String, destructive: Bool = false) -> Bool {
        let dialog = NSAlert()
        dialog.messageText = title
        dialog.informativeText = detail
        let accept = dialog.addButton(withTitle: button)
        let cancel = dialog.addButton(withTitle: tr("取消"))
        if destructive {
            accept.hasDestructiveAction = true
            accept.keyEquivalent = ""
            cancel.keyEquivalent = "\r"
        }
        return dialog.runModal() == .alertFirstButtonReturn
    }
}
