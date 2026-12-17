import AppKit
import SwiftUI
import FileLaneCore

extension Workspace {
    func bringForward() {
        guard let window else { return }
        desktop.lower()
        if NSApp.isHidden { NSApp.unhide(nil) }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        pane.focusToken += 1
    }
}

@Observable @MainActor
final class DesktopController {
    private let defaults: UserDefaults
    private(set) var root: URL
    private(set) var enabled = false
    private(set) var inFront = false
    private(set) var pane: Pane
    var showVolumes: Bool { didSet { defaults.set(showVolumes, forKey: "desktop.volumes") } }
    var iconSize: Double { didSet { defaults.set(iconSize, forKey: "desktop.iconSize") } }
    @ObservationIgnored private weak var workspace: Workspace?
    @ObservationIgnored private weak var priorWindow: NSWindow?
    @ObservationIgnored private var priorApp: NSRunningApplication?
    @ObservationIgnored private(set) var window: DesktopWindow?

    static var systemDesktop: URL {
        FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop", isDirectory: true)
    }

    init(defaults: UserDefaults) {
        self.defaults = defaults
        let path = defaults.string(forKey: "desktop.path") ?? ""
        let url = path.hasPrefix("/") ? URL(fileURLWithPath: path, isDirectory: true).asFolder : Self.systemDesktop
        root = url
        showVolumes = defaults.object(forKey: "desktop.volumes") as? Bool ?? true
        let saved = defaults.double(forKey: "desktop.iconSize")
        iconSize = (48...96).contains(saved) ? saved : 64
        pane = Pane(url, defaults: defaults, desktop: true)
    }

    func start(_ model: Workspace) {
        workspace = model
        NotificationCenter.default.addObserver(self, selector: #selector(updateScreen),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        if defaults.bool(forKey: "desktop.enabled") { setEnabled(true, show: false) }
    }

    func setEnabled(_ value: Bool, show: Bool = true) {
        guard let workspace else { return }
        if value && !enabled {
            guard let screen = NSScreen.screens.first else { return }
            let desk = DesktopWindow(model: workspace, screen: screen)
            window = desk
            enabled = true
            pane.appear()
            desk.orderFront(nil)
        } else if !value {
            tearDown()
        }
        defaults.set(value, forKey: "desktop.enabled")
        workspace.hotKeys.refresh()
        if value && show { present() }
    }

    private func tearDown() {
        lower()
        pane.disappear()
        window?.close()
        window = nil
        enabled = false
        inFront = false
    }

    func stop() {
        NotificationCenter.default.removeObserver(self)
        tearDown()
        workspace = nil
    }

    @objc private func updateScreen() {
        guard let screen = NSScreen.screens.first else { return }
        window?.fit(screen)
    }

    func refreshLanguage() {
        window?.title = tr("FileLane 桌面")
        pane.refreshLanguage()
    }

    func setRoot(_ url: URL) {
        guard url.isFileURL, !url.path.isEmpty else { return }
        let folder = url.asFolder
        if folder.path == Self.systemDesktop.path { defaults.removeObject(forKey: "desktop.path") }
        else { defaults.set(folder.path, forKey: "desktop.path") }
        guard folder != root else { return }
        window?.dismissPreview()
        pane.disappear()
        root = folder
        pane = Pane(folder, defaults: defaults, desktop: true)
        if enabled { pane.appear() }
    }

    func chooseRoot() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = workspace?.pane.directory
        panel.prompt = tr("选为桌面")
        panel.begin { [weak self] response in
            if response == .OK, let url = panel.url { self?.setRoot(url) }
        }
    }

    func present() {
        guard let window else { return }
        if !inFront {
            priorWindow = NSApp.keyWindow
            priorApp = NSApp.isActive ? nil : NSWorkspace.shared.frontmostApplication
        }
        if NSApp.isHidden { NSApp.unhide(nil) }
        inFront = true
        window.level = .normal
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func lower() {
        guard inFront else { return }
        inFront = false
        priorWindow = nil
        priorApp = nil
        window?.level = DesktopWindow.restingLevel
    }

    func toggleFront() {
        if inFront { dismissFront() } else { present() }
    }

    func dismissFront() {
        let previous = inFront ? priorApp : nil
        let previousWindow = inFront ? priorWindow : nil
        lower()
        if let previous, !previous.isTerminated, previous != .current {
            NSApp.yieldActivation(to: previous)
            if previous.activate() { return }
        }
        if let previousWindow, previousWindow !== window, previousWindow.isVisible, !previousWindow.isMiniaturized {
            previousWindow.makeKeyAndOrderFront(nil)
        } else { workspace?.bringForward() }
    }

    func openFolder(_ url: URL) {
        workspace?.bringForward()
        workspace?.receive([.folder(url.asFolder)])
    }

    func open(_ item: FileItem) {
        if item.isDirectory { openFolder(item.url); return }
        lower()
        workspace?.open(item)
    }

    func select(_ item: FileItem, extending: Bool) {
        if extending {
            if !pane.selection.insert(item.url).inserted { pane.selection.remove(item.url) }
        } else { pane.selection = [item.url] }
    }

    @ObservationIgnored private(set) var editing = false

    func edit(_ command: Shortcut) {
        guard let workspace, !editing else { return }
        editing = true
        defer {
            editing = false
            if inFront { window?.makeKeyAndOrderFront(nil) }
        }
        switch command {
        case .newFolder, .newFile: workspace.create(folder: command == .newFolder, in: pane)
        case .copy, .cut: workspace.copy(cut: command == .cut, from: pane)
        case .paste: workspace.paste(into: pane)
        case .rename: workspace.rename(in: pane)
        case .trash: workspace.trash(in: pane)
        default: break
        }
    }

    func handleKey(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(KeyChord.allowedFlags)
        if event.keyCode == 53 && flags.isEmpty {
            if window?.dismissPreview() != true {
                if inFront { dismissFront() } else { pane.selection = [] }
            }
            return true
        }
        if (event.keyCode == 49 && flags.isEmpty) || (flags == .command && event.keyCode == 16) {
            if window?.dismissPreview() != true { window?.presentPreview(pane.paths) }
            return true
        }
        if (event.keyCode == 36 && flags.isEmpty) || (flags == .command && event.keyCode == 31) {
            let selected = pane.selected
            if let first = selected.first {
                if selected.allSatisfy(\.isDirectory) {
                    workspace?.bringForward()
                    workspace?.receive(selected.map { .folder($0.url.asFolder) })
                } else { open(first) }
            }
            return true
        }
        if flags == .command, event.keyCode == 0 { pane.selection = Set(pane.items.map(\.url)); return true }
        guard let workspace else { return false }
        let chord = KeyChord(event: event)
        guard chord != .empty else { return false }
        if chord == workspace.keyboard[.refresh] {
            pane.load()
            workspace.refreshVolumes()
            return true
        }
        let commands: [Shortcut] = [.newFolder, .newFile, .copy, .cut, .paste, .trash]
        guard let command = commands.first(where: { workspace.keyboard[$0] == chord }) else { return false }
        if !event.isARepeat { edit(command) }
        return true
    }
}

final class DesktopWindow: PreviewHostWindow {
    static let restingLevel = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
    private weak var desktop: DesktopController?
    private let frameModel = DesktopInsets()
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { desktop?.inFront == true }
    override func readerDidClose() {
        guard desktop?.inFront == true, isVisible else { return }
        makeKeyAndOrderFront(nil)
    }

    init(model: Workspace, screen: NSScreen) {
        desktop = model.desktop
        super.init(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        title = tr("FileLane 桌面")
        level = Self.restingLevel
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
        isExcludedFromWindowsMenu = true
        hasShadow = false
        isMovable = false
        canHide = false
        animationBehavior = .none
        tabbingMode = .disallowed
        let insets = frameModel
        let host = NSHostingView(rootView: LocalizedContent(workspace: model) {
            DesktopView(model: model, insets: insets)
        })
        host.sizingOptions = []
        contentView = host
        fit(screen)
    }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    func fit(_ screen: NSScreen) {
        let frame = screen.frame, visible = frame.intersection(screen.visibleFrame)
        frameModel.padding = EdgeInsets(top: frame.maxY - visible.maxY, leading: visible.minX - frame.minX,
                                       bottom: visible.minY - frame.minY, trailing: frame.maxX - visible.maxX)
        setFrame(frame, display: true)
    }

    override func resignKey() {
        super.resignKey()
        // A reader or Quick Look takes key status briefly. Keep the desktop
        // in front underneath it so closing a preview returns to the selection.
        if !isPresentingPreview && desktop?.editing != true { desktop?.lower() }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        desktop?.handleKey(event) == true || super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown && desktop?.handleKey(event) == true { return }
        super.sendEvent(event)
    }
}

@Observable @MainActor
final class DesktopInsets { var padding = EdgeInsets() }
