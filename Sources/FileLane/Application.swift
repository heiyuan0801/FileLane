import AppKit
import FileLaneCore
import SwiftUI

@main
@MainActor
struct FileLaneApp {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.setActivationPolicy(.regular)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var window: BrowserWindow!
    private var pendingURLs = [URL]()
    private var opening: Task<Void, Never>?
    private var pendingServices = [([URL], Bool)]()
    private lazy var services = FinderServices { [weak self] urls, reveal in
        self?.handleService(urls, reveal: reveal)
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.servicesProvider = services
        if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String {
            let build = Bundle.main.bundlePath + "#" + version
            if UserDefaults.standard.string(forKey: "servicesBuild") != build {
                NSUpdateDynamicServices()
                UserDefaults.standard.set(build, forKey: "servicesBuild")
            }
        }
    }

    private func handleService(_ urls: [URL], reveal: Bool) {
        guard let window else { pendingServices.append((urls, reveal)); return }
        if reveal {
            window.model.bringForward()
            window.model.receiveLocations(urls)
        } else { open(urls, foldersOnly: true) }
    }

    // Finder can send the first Open event before didFinishLaunching.
    func application(_ application: NSApplication, open urls: [URL]) {
        guard window != nil else { pendingURLs.append(contentsOf: urls); return }
        open(urls)
    }

    private func open(_ urls: [URL], foldersOnly: Bool = false) {
        guard !urls.isEmpty else { return }
        let previous = opening
        opening = Task { [weak self] in
            let requests = await Task.detached(priority: .userInitiated) {
                OpenTarget.resolve(urls).filter { target in
                    if case .folder = target { return true }
                    return !foldersOnly
                }
            }.value
            await previous?.value
            guard !requests.isEmpty, let window = self?.window else { return }
            window.model.bringForward()
            window.model.receive(requests)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let arguments = CommandLine.arguments.dropFirst().filter { $0.hasPrefix("/") }
            .map { URL(fileURLWithPath: $0, isDirectory: $0.hasSuffix("/")) }
        let requests = arguments + pendingURLs.filter(\.isFileURL)
        pendingURLs.removeAll()
        guard !requests.isEmpty else { start(with: []); return }
        // Decide the initial location from real file metadata, just like
        // subsequent Open events. URL syntax alone cannot identify packages
        // or a folder whose name ends in .zip.
        Task {
            let targets = await Task.detached(priority: .userInitiated) { OpenTarget.resolve(requests) }.value
            start(with: targets)
        }
    }

    private func start(with targets: [OpenTarget]) {
        let root = targets.first?.container ?? FileManager.default.homeDirectoryForCurrentUser
        let model = Workspace(start: root)
        AppLanguage.active = model.language
        window = BrowserWindow(model: model)
        NSApp.mainMenu = model.mainMenu()
        model.applyTheme(model.defaults.string(forKey: "theme") ?? "跟随系统", save: false)
        model.refreshVolumes()
        model.desktop.start(model)
        model.hotKeys.start(model)
        for event in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(volumesChanged), name: event, object: nil)
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        if targets.isEmpty { DispatchQueue.main.async { model.pane.focusToken += 1 } }
        else { model.receive(targets) }
        // A second event can arrive while the initial metadata is being read.
        let queued = pendingURLs
        pendingURLs.removeAll()
        open(queued)
        let serviceRequests = pendingServices
        pendingServices.removeAll()
        for (urls, reveal) in serviceRequests { handleService(urls, reveal: reveal) }
    }
    @objc func volumesChanged() { window.model.refreshVolumes() }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag || window?.isVisible == false || window?.isMiniaturized == true { window?.model.bringForward() }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        guard let window else { return }
        window.model.hotKeys.stop()
        window.model.desktop.stop()
        window.dismissPreview()
        for archive in Array(window.model.archiveWindows.values) { archive.close() }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if window?.model.busy != nil || window?.model.archiveJob.running == true {
            window.makeKeyAndOrderFront(nil)
            window.model.speak(tr("请等待操作完成后退出"))
            return .terminateCancel
        }
        if let archive = window?.model.archiveWindows.values.first(where: { $0.browser.job.running }) {
            archive.makeKeyAndOrderFront(nil)
            return .terminateCancel
        }
        return .terminateNow
    }
}

final class BrowserWindow: PreviewHostWindow {
    let model: Workspace

    init(model: Workspace) {
        self.model = model
        super.init(contentRect: NSRect(x: 0, y: 0, width: 1250, height: 780),
                   styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                   backing: .buffered, defer: false)
        model.window = self
        title = tr("FileLane")
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        titlebarSeparatorStyle = .none
        isReleasedWhenClosed = false
        tabbingMode = .disallowed
        contentMinSize = NSSize(width: 820, height: 510)
        let hosting = NSHostingView(rootView: LocalizedContent(workspace: model) { Explorer(model: model) })
        hosting.sizingOptions = []
        contentView = hosting
        center()
        setFrameAutosaveName("Wenjian.browser")
    }

    override func becomeKey() {
        super.becomeKey()
        if firstResponder == nil || firstResponder === self { model.pane.focusToken += 1 }
    }

    func quickLook() {
        if !dismissPreview() { presentPreview(model.pane.paths) }
    }
}

private final class Action: NSMenuItem, NSMenuItemValidation {
    var execute: () -> Void = {}
    var check: () -> Bool = { true }
    var marked: (() -> Bool)?
    @objc func runAction() { execute() }
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if let marked { state = marked() ? .on : .off }
        return check()
    }
}

extension NSMenu {
    @MainActor
    func add(_ name: String, _ key: String = "", _ flags: NSEvent.ModifierFlags = .command,
             icon: String? = nil, marked: (() -> Bool)? = nil, when check: @escaping () -> Bool = { true }, _ action: @escaping () -> Void) {
        let item = Action(title: name, action: #selector(Action.runAction), keyEquivalent: key)
        item.keyEquivalentModifierMask = flags
        item.target = item
        item.execute = action
        item.check = check
        item.marked = marked
        if let marked { item.state = marked() ? .on : .off }
        if let icon { item.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil) }
        addItem(item)
    }

    @MainActor
    func group(_ name: String, _ build: (NSMenu) -> Void) {
        let sub = NSMenu(title: name)
        let item = addItem(withTitle: name, action: nil, keyEquivalent: "")
        item.submenu = sub
        build(sub)
    }
}

extension Workspace {
    private var editor: NSTextView? { NSApp.keyWindow?.firstResponder as? NSTextView }

    private var currentArchive: ArchiveBrowser? { (NSApp.keyWindow as? ArchiveWindow)?.browser }

    func command(_ menu: NSMenu, _ command: Shortcut, icon: String? = nil,
                 marked: (() -> Bool)? = nil, when check: @escaping () -> Bool = { true },
                 _ action: @escaping () -> Void) {
        let chord = command.group == .global && !hotKeys.active.contains(command) ? KeyChord.empty : keyboard[command]
        menu.add(command.title, chord.key, chord.flags, icon: icon, marked: marked, when: check, action)
    }

    func addSorting(to menu: NSMenu, fixed: (any SortableListing)? = nil) {
        let target: () -> (any SortableListing)? = { [weak self] in
            if let fixed { return fixed }
            guard let self else { return nil }
            if NSApp.keyWindow is DesktopWindow { return self.desktop.pane }
            if let archive = self.currentArchive { return archive.index == nil ? nil : archive }
            return NSApp.keyWindow === self.window ? self.pane : nil
        }
        menu.group(tr("排序方式")) { choices in
            for key in fixed?.availableKeys ?? SortKey.allCases {
                command(choices, key.shortcut, marked: { target()?.sort == key },
                        when: { target()?.availableKeys.contains(key) == true }) { target()?.order(key) }
            }
            choices.addItem(.separator())
            choices.add(tr("升序"), marked: { target()?.ascending == true }, when: { target() != nil }) {
                target()?.setAscending(true)
            }
            choices.add(tr("降序"), marked: { target()?.ascending == false }, when: { target() != nil }) {
                target()?.setAscending(false)
            }
            command(choices, .reverse, when: { target() != nil }) {
                if let listing = target() { listing.order(listing.sort) }
            }
            choices.addItem(.separator())
            command(choices, .foldersFirst, marked: { target()?.foldersFirst == true },
                    when: { target() != nil }) { target()?.toggleFoldersFirst() }
            if fixed == nil || fixed is Pane {
                choices.addItem(.separator())
                choices.add(tr("使用默认排序"), when: { (target() as? Pane)?.usesDefaultOrder == false }) {
                    (target() as? Pane)?.resetOrder()
                }
            }
        }
    }

    func mainMenu() -> NSMenu {
        let menu = NSMenu()
        let main = { NSApp.keyWindow === self.window }
        let browsing = { main() && self.editor == nil }
        let files = { main() || self.currentArchive != nil }
        let archiveSelection = { self.editor == nil && self.currentArchive?.selection.isEmpty == false }
        let selected = { browsing() && !self.pane.selection.isEmpty }
        let canEdit = { self.editor?.isEditable == true || selected() }
        menu.group(tr("FileLane")) { m in
            m.add(tr("关于 FileLane")) { NSApp.orderFrontStandardAboutPanel(nil) }
            m.addItem(.separator())
            command(m, .settings) { self.showSettings() }
            m.add(tr("桌面与系统…"), icon: "desktopcomputer") { self.showSettings(.integration) }
            command(m, .shortcuts) { self.showSettings(.shortcuts) }
            m.group(tr("语言")) { choices in
                for language in AppLanguage.allCases {
                    choices.add(language.title, marked: { self.language == language }) { self.setLanguage(language) }
                }
            }
            m.addItem(.separator())
            m.add(tr("FileLane 桌面模式"), icon: "rectangle.on.rectangle", marked: { self.desktop.enabled }) {
                self.desktop.setEnabled(!self.desktop.enabled)
            }
            command(m, .showDesktop, when: { self.desktop.enabled }) { self.desktop.toggleFront() }
            m.addItem(.separator())
            command(m, .hide) { NSApp.hide(nil) }
            command(m, .hideOthers) { NSApp.hideOtherApplications(nil) }
            m.add(tr("全部显示")) { NSApp.unhideAllApplications(nil) }
            m.addItem(.separator())
            command(m, .quit) { NSApp.terminate(nil) }
        }
        menu.group(tr("文件")) { m in
            command(m, .newTab, when: main) { self.newTab() }
            command(m, .close) {
                if main() { self.close(self.tab) }
                else if NSApp.keyWindow is DesktopWindow { self.desktop.dismissFront() }
                else { NSApp.keyWindow?.performClose(nil) }
            }
            command(m, .chooseFolder, when: main) { self.chooseFolder() }
            m.addItem(.separator())
            command(m, .newFolder, when: browsing) { self.create(folder: true) }
            command(m, .newFile, when: browsing) { self.create(folder: false) }
            command(m, .open, when: { selected() || archiveSelection() }) {
                if let archive = self.currentArchive { archive.openSelection() }
                else if let item = self.pane.selected.first { self.open(item) }
            }
            command(m, .terminal, when: {
                browsing() && self.pane.terminalDirectory != nil
            }) {
                if let directory = self.pane.terminalDirectory { self.openTerminal(at: directory) }
            }
            m.add(tr("重命名…"), when: selected) { self.rename() }
            command(m, .quickLook, when: { selected() || archiveSelection() || NSApp.keyWindow is TextPreviewWindow }) {
                if let archive = self.currentArchive { archive.quickLook() }
                else if let reader = NSApp.keyWindow as? TextPreviewWindow { reader.close() }
                else { self.window?.quickLook() }
            }
            command(m, .compress, when: selected) { self.compress(self.pane.paths) }
            m.add(tr("压缩到…"), when: selected) { self.chooseCompression(self.pane.paths) }
            command(m, .extract, when: {
                self.currentArchive?.index != nil || (selected() && self.pane.selection.count == 1 && self.pane.selected.first?.isArchive == true)
            }) {
                if let archive = self.currentArchive { archive.extract() }
                else if let url = self.pane.paths.first { self.chooseExtraction(url) }
            }
            command(m, .extractSelection, when: archiveSelection) { self.currentArchive?.extract(selectedOnly: true) }
            command(m, .collect, when: selected) { self.collect() }
            command(m, .trash, when: selected) { self.trash() }
        }
        menu.group(tr("编辑")) { m in
            command(m, .undo, when: { self.editor?.undoManager?.canUndo == true }) { self.editor?.undoManager?.undo() }
            command(m, .redo, when: { self.editor?.undoManager?.canRedo == true }) { self.editor?.undoManager?.redo() }
            m.addItem(.separator())
            command(m, .cut, when: canEdit) { if let e = self.editor { e.cut(nil) } else { self.copy(cut: true) } }
            command(m, .copy, when: { self.editor != nil || selected() || archiveSelection() }) {
                if let e = self.editor { e.copy(nil) }
                else if let archive = self.currentArchive { archive.copyNames(paths: false) }
                else { self.copy(cut: false) }
            }
            command(m, .paste, when: { self.editor?.isEditable == true || browsing() }) { if let e = self.editor { e.paste(nil) } else { self.paste() } }
            command(m, .move, when: browsing) { self.paste(forceMove: true) }
            command(m, .copyPath, when: { browsing() || archiveSelection() }) {
                if let archive = self.currentArchive { archive.copyNames(paths: true) }
                else { self.copyPaths() }
            }
            command(m, .selectAll, when: { files() || self.editor != nil }) {
                if let editor = self.editor { editor.selectAll(nil) }
                else if let archive = self.currentArchive { archive.selection = Set(archive.items.map(\.url)) }
                else { self.pane.selection = Set(self.pane.items.map(\.url)) }
            }
            m.addItem(.separator())
            command(m, .find, when: { files() || NSApp.keyWindow is TextPreviewWindow }) {
                if let reader = NSApp.keyWindow as? TextPreviewWindow { reader.showFind() }
                else if let archive = self.currentArchive { archive.searchToken += 1 }
                else { self.searchToken += 1 }
            }
        }
        menu.group(tr("显示")) { m in
            for layout in Layout.allCases {
                command(m, layout.shortcut, marked: { main() && self.pane.layout == layout },
                        when: main) { self.pane.setLayout(layout) }
            }
            addSorting(to: m)
            m.addItem(.separator())
            command(m, .split, when: main) { self.tab.split(self.defaults) }
            command(m, .inspector, when: main) { self.toggleInspector() }
            command(m, .sidebar, when: main) { self.sidebar.toggle() }
            command(m, .hidden, when: files) {
                if let archive = self.currentArchive { archive.toggleHidden() } else { self.toggleHidden() }
            }
            m.group(tr("外观")) { choices in
                for theme in Workspace.themes {
                    choices.add(tr(theme), marked: { self.theme == theme }) { self.applyTheme(theme) }
                }
            }
            command(m, .refresh, when: files) {
                if let archive = self.currentArchive { archive.reload() }
                else {
                    self.tab.panes.forEach { $0.load() }
                    self.navigation.tree.reload(hidden: self.pane.hidden)
                    self.refreshVolumes()
                }
            }
        }
        menu.group(tr("前往")) { m in
            command(m, .location, when: main) { self.locationToken += 1 }
            command(m, .goFolder, when: main) { self.locationToken += 1 }
            command(m, .back, when: files) {
                if let archive = self.currentArchive { archive.back() } else { self.pane.back() }
            }
            command(m, .forward, when: files) {
                if let archive = self.currentArchive { archive.forward() } else { self.pane.forward() }
            }
            command(m, .up, when: files) {
                if let archive = self.currentArchive { archive.up() } else { self.pane.up() }
            }
            command(m, .home, when: main) { self.pane.go(FileManager.default.homeDirectoryForCurrentUser) }
            command(m, .favorite, when: main) { self.toggleFavorite(self.pane.directory) }
        }
        menu.group(tr("窗口")) { m in
            command(m, .summon, icon: "macwindow") { self.bringForward() }
            let regular = { !(NSApp.keyWindow is DesktopWindow) }
            command(m, .minimize, when: regular) { NSApp.keyWindow?.miniaturize(nil) }
            m.add(tr("缩放"), when: regular) { NSApp.keyWindow?.zoom(nil) }
            command(m, .fullscreen, when: regular) { NSApp.keyWindow?.toggleFullScreen(nil) }
            command(m, .previousTab, when: main) { self.cycle(-1) }
            command(m, .nextTab, when: main) { self.cycle(1) }
        }
        return menu
    }
}
