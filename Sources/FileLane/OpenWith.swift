import FileLaneCore
import AppKit
import UniformTypeIdentifiers

extension Workspace {
    func addOpenWithMenu(to menu: NSMenu, file: URL) {
        let item = menu.addItem(withTitle: tr("打开方式"), action: nil, keyEquivalent: "")
        item.image = NSImage(systemSymbolName: "macwindow", accessibilityDescription: nil)
        let submenu = NSMenu(title: item.title)
        let provider = OpenWithProvider(workspace: self, file: file)
        // NSMenu's delegate is weak. Keep the provider only as long as this menu item.
        item.representedObject = provider
        submenu.delegate = provider
        item.submenu = submenu
    }

    func openDocument(_ file: URL, with application: URL) {
        Task {
            do {
                _ = try await NSWorkspace.shared.open([file], withApplicationAt: application,
                                                      configuration: NSWorkspace.OpenConfiguration())
            } catch {
                showError(tr("无法使用“%@”打开“%@”。\n%@", application.appTitle, file.lastPathComponent, error.localizedDescription))
            }
        }
    }

    fileprivate func chooseApplication(for file: URL) {
        let panel = NSOpenPanel()
        panel.title = tr("选择打开“%@”的应用", file.lastPathComponent)
        panel.prompt = tr("打开")
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.allowedContentTypes = [.applicationBundle]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let application = panel.url {
            openDocument(file, with: application)
        }
    }
}

private extension URL {
    var appTitle: String {
        let title = FileManager.default.displayName(atPath: path)
        return title.lowercased().hasSuffix(".app") ? String(title.dropLast(4)) : title
    }
}

/// Resolve handlers only when the submenu is requested. Capture the clicked URL,
/// since the active selection can change while the application picker is open.
@MainActor
private final class OpenWithProvider: NSObject, NSMenuDelegate {
    private weak var workspace: Workspace?
    private let file: URL

    init(workspace: Workspace, file: URL) {
        self.workspace = workspace
        self.file = file
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu.numberOfItems == 0, let workspace else { return }
        let system = NSWorkspace.shared
        let preferred = system.urlForApplication(toOpen: file)
        var candidates = (preferred.map { [$0] } ?? []) + system.urlsForApplications(toOpen: file)
        // Some editors can open a project folder without registering as a folder handler.
        let attributes = try? file.resolvingSymlinksInPath().resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        if attributes?.isDirectory == true && attributes?.isPackage != true {
            let editors = ["com.todesktop.230313mzl4w4u92", "com.microsoft.VSCode",
                           "dev.zed.Zed", "com.google.antigravity-ide", "com.sublimetext.4"]
            candidates += editors.compactMap { system.urlForApplication(withBundleIdentifier: $0) }
        }
        var seen = Set<String>()
        for app in candidates {
            let identity = Bundle(url: app)?.bundleIdentifier ?? app.resolvingSymlinksInPath().path
            guard identity != Bundle.main.bundleIdentifier, seen.insert(identity).inserted else { continue }
            let title = app.appTitle + (app == preferred ? tr("（默认）") : "")
            menu.add(title) { [file] in workspace.openDocument(file, with: app) }
            let icon = system.icon(forFile: app.path).copy() as? NSImage
            icon?.size = NSSize(width: 16, height: 16)
            menu.items.last?.image = icon
            menu.items.last?.toolTip = app.path
        }
        if menu.numberOfItems > 0 { menu.addItem(.separator()) }
        menu.add(tr("选择其他应用…"), icon: "ellipsis.circle") { [file] in workspace.chooseApplication(for: file) }
    }
}
