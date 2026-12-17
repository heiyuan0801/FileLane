import AppKit
import SwiftUI
import FileLaneCore

extension Pane {
    /// Resolve against the clicked results, which can be outside the displayed folder.
    var terminalDirectory: URL? {
        if selection.isEmpty { return globalSearch ? nil : directory }
        if selection.count == 1, let url = selection.first {
            guard let item = items.first(where: { $0.url == url }) else { return nil }
            return item.isDirectory ? item.url.asFolder : url.deletingLastPathComponent()
        }
        return containingDirectory
    }

    var containingDirectory: URL? {
        guard let parent = selection.first?.deletingLastPathComponent(),
              selection.allSatisfy({ $0.deletingLastPathComponent() == parent }) else { return nil }
        return parent
    }
}

enum TerminalDestination {
    static func validate(_ url: URL) throws -> URL {
        var folder: ObjCBool = false
        guard url.isFileURL, FileManager.default.fileExists(atPath: url.path, isDirectory: &folder),
              folder.boolValue else {
            throw CocoaError(.fileReadNoSuchFile, userInfo: [NSURLErrorKey: url])
        }
        return url.asFolder
    }
}

extension Workspace {
    func openTerminal(at directory: URL) {
        guard let application = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else {
            showError(tr("找不到系统的“终端”应用。"))
            return
        }
        Task {
            // Pass a folder URL to Terminal. Never send commands or open the selected file itself.
            let folder: URL
            do {
                folder = try await Task.detached(priority: .userInitiated) {
                    try TerminalDestination.validate(directory)
                }.value
            } catch {
                showError(tr("无法访问这个文件夹，请确认它仍然存在且有访问权限。\n%@", directory.path))
                return
            }
            do {
                _ = try await NSWorkspace.shared.open([folder], withApplicationAt: application, configuration: .init())
            } catch {
                showError(tr("无法在终端中打开“%@”。\n%@", folder.title, error.localizedDescription))
            }
        }
    }

    func copyText(_ lines: [String], confirmation: String) {
        guard !lines.isEmpty else { return }
        let board = NSPasteboard.general
        board.clearContents()
        let success = board.setString(lines.joined(separator: "\n"), forType: .string)
        speak(success ? confirmation : tr("写入剪贴板失败"))
    }

    func contextualMenu() -> NSMenu {
        let menu = NSMenu()
        let source = pane
        let selected = source.selected
        let urls = selected.map(\.url)
        let local = !source.globalSearch
        let current = source.directory

        if selected.count == 1, let item = selected.first {
            menu.add(item.isArchive ? tr("浏览压缩包") : tr("打开"), icon: item.isArchive ? "doc.zipper" : "arrow.up.forward.app") { self.open(item) }
            addOpenWithMenu(to: menu, file: item.url)
            if item.isDirectory {
                menu.add(tr("在新标签页中打开"), icon: "plus.square") { self.newTab(item.url) }
                menu.add(tr("在另一栏打开"), icon: "rectangle.split.2x1") {
                    if let opposite = self.tab.opposite { opposite.go(item.url) }
                    else { self.tab.split(self.defaults, target: item.url) }
                }
            }
        } else if selected.isEmpty && local {
            command(menu, .newFolder, icon: "folder.badge.plus") { self.create(folder: true) }
            command(menu, .newFile, icon: "doc.badge.plus") { self.create(folder: false) }
            menu.add(tr("粘贴"), icon: "doc.on.clipboard") { self.paste() }
            menu.addItem(.separator())
        }

        if let directory = source.terminalDirectory {
            command(menu, .terminal, icon: "terminal") {
                self.openTerminal(at: directory)
            }
            menu.items.last?.toolTip = directory.path
        }

        if selected.isEmpty {
            if local {
                addOpenWithMenu(to: menu, file: current)
                menu.add(tr("在访达中打开"), icon: "macwindow") { self.openInFinder(current) }
                menu.add(tr("复制当前路径"), icon: "link") { self.copyText([current.path], confirmation: tr("已复制路径")) }
                favoriteCommand(menu, current)
                menu.addItem(.separator())
            }
            addSorting(to: menu, fixed: source)
            command(menu, .refresh, icon: "arrow.clockwise") { source.load() }
            menu.add(source.hidden ? tr("不显示隐藏文件") : tr("显示隐藏文件"), icon: "eye") { self.toggleHidden() }
            return menu
        }

        if let parent = source.containingDirectory, source.searching {
            menu.add(tr("打开所在文件夹"), icon: "folder") { source.go(parent, selecting: urls) }
        }
        menu.add(tr("快速查看"), icon: "eye") { self.window?.quickLook() }
        menu.add(tr("在访达中显示"), icon: "magnifyingglass") { NSWorkspace.shared.activateFileViewerSelecting(urls) }
        if selected.count == 1, let item = selected.first, item.isDirectory { favoriteCommand(menu, item.url) }

        menu.addItem(.separator())
        archiveCommands(menu, items: selected)
        menu.addItem(.separator())
        menu.add(tr("复制"), icon: "doc.on.doc") { self.copy(cut: false) }
        menu.add(tr("剪切"), icon: "scissors") { self.copy(cut: true) }
        if local { menu.add(tr("粘贴"), icon: "doc.on.clipboard") { self.paste() } }
        menu.add(tr("复制名称"), icon: "textformat") { self.copyText(selected.map(\.name), confirmation: tr("已复制名称")) }
        command(menu, .copyPath, icon: "link") { self.copyText(urls.map(\.path), confirmation: tr("已复制路径")) }
        if local && !source.searching {
            menu.add(tr("制作副本"), icon: "plus.square.on.square") { self.transfer(urls, to: source, move: false) }
        }
        command(menu, .collect, icon: "tray.and.arrow.down") { self.collect() }
        if let opposite = tab.opposite, !opposite.globalSearch {
            menu.add(tr("复制到另一栏")) { self.transfer(urls, to: opposite, move: false) }
            menu.add(tr("移动到另一栏")) { self.transfer(urls, to: opposite, move: true) }
        }
        if local {
            menu.group(tr("新建")) { sub in
                sub.add(tr("新建文件夹…"), icon: "folder.badge.plus") { self.create(folder: true) }
                sub.add(tr("新建文件…"), icon: "doc.badge.plus") { self.create(folder: false) }
            }
        }
        menu.addItem(.separator())
        menu.add(selected.count > 1 ? tr("批量重命名…") : tr("重命名…"), icon: "pencil") { self.rename() }
        menu.add(tr("移到废纸篓…"), icon: "trash") { self.trash() }
        return menu
    }

    private func favoriteCommand(_ menu: NSMenu, _ url: URL) {
        menu.add(favorites.contains(url.asFolder) ? tr("取消收藏") : tr("添加到收藏"), icon: "star") { self.toggleFavorite(url) }
    }
}

/// Folder menus on navigation controls always act on the clicked folder, regardless of the selection.
struct FolderCommands: View {
    let model: Workspace
    let directory: URL
    var body: some View {
        Button { model.openTerminal(at: directory) } label: { Label(tr("在终端中打开"), systemImage: "terminal") }
        Button(tr("在访达中打开")) { model.openInFinder(directory) }
        Button(tr("复制路径")) { model.copyText([directory.path], confirmation: tr("已复制路径")) }
    }
}
