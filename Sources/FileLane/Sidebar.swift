import FileLaneCore
import SwiftUI

private struct SidebarPlace: Identifiable {
    let url: URL
    let icon: String
    var id: URL { url }

    static let all: [Self] = {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let places = [("Desktop", "desktopcomputer"), ("Downloads", "arrow.down.circle"),
                      ("Documents", "doc.text"), ("Pictures", "photo.on.rectangle"),
                      ("Movies", "film"), ("Music", "music.note")]
        return [Self(url: home, icon: "house")] + places.map {
            Self(url: home.appendingPathComponent($0.0, isDirectory: true), icon: $0.1)
        } + [Self(url: URL(fileURLWithPath: "/Applications", isDirectory: true), icon: "square.grid.2x2")]
    }()
}

struct Sidebar: View {
    let model: Workspace
    @State private var showShelf = false
    @State private var revealTask: Task<Void, Never>?
    private var nav: SidebarModel { model.navigation }
    private var tree: DirectoryTree { nav.tree }

    var body: some View {
        ScrollViewReader { proxy in
            VStack(spacing: 0) {
                HStack(spacing: 2) {
                    Spacer(minLength: 66)
                    IconButton("scope", tr("定位当前文件夹")) { reveal(in: proxy) }
                        .disabled(model.pane.globalSearch)
                    IconButton("gearshape", model.keyboard.hint(.settings)) { model.showSettings() }
                    IconButton("sidebar.left", model.keyboard.hint(.sidebar, tr("隐藏侧边栏"))) { model.sidebar = false }
                }
                .padding(.trailing, 11).padding(.top, 6).frame(height: 60).background(WindowDrag())
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        tabs
                        favorites
                        places
                        volumes
                    }
                    .padding(.horizontal, 11).padding(.bottom, 16)
                }
                shelf
            }
        }
        .background(
            LinearGradient(colors: [Color.ocean.opacity(0.043), Color.ocean.opacity(0.009)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
                .background(Color.cloud)
        )
        .onDisappear { revealTask?.cancel() }
        .onChange(of: model.pane.directory) { revealTask?.cancel() }
        .onChange(of: model.volumes, initial: true) {
            tree.removeMissingRoots(model.volumes, from: .volumes)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshVolumes()
        }
        .task {
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(45)) } catch { return }
                if NSApp.isActive { model.refreshVolumes() }
            }
        }
    }

    @ViewBuilder private var tabs: some View {
        header(.tabs, count: model.tabs.count) {
            IconButton("plus", model.keyboard.hint(.newTab)) { model.newTab() }
        }
        if !nav.collapsed.contains(.tabs) {
            ForEach(model.tabs) { tab in
                TabRow(model: model, tab: tab).padding(.vertical, 1)
            }
        }
    }

    @ViewBuilder private var favorites: some View {
        let pinned = model.favorites.contains(model.pane.directory)
        header(.favorites, count: model.favorites.count) {
            IconButton(pinned ? "star.fill" : "star", pinned ? tr("取消收藏") : model.keyboard.hint(.favorite, tr("收藏当前文件夹")),
                       active: pinned) { model.toggleFavorite(model.pane.directory) }
                .disabled(model.pane.globalSearch)
        }
        .modifier(FavoriteDropZone(model: model))
        .padding(.top, 11)
        if !nav.collapsed.contains(.favorites) {
            if model.favorites.isEmpty {
                Button { model.toggleFavorite(model.pane.directory) } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "folder.badge.plus").foregroundStyle(Color.ocean)
                        Text(tr("拖入文件夹或点此收藏")).lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        let shortcut = model.keyboard[.favorite]
                        if shortcut != .empty {
                            Text(shortcut.display).font(.system(size: 10)).lineLimit(1)
                        }
                    }
                    .font(.system(size: 11.5)).foregroundStyle(.secondary)
                    .padding(.horizontal, 10).padding(.vertical, 9)
                    .frame(maxWidth: .infinity, minHeight: 36)
                    .background(Color.canvas.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
                    .overlay {
                        RoundedRectangle(cornerRadius: 8).strokeBorder(.secondary.opacity(0.25),
                                                                       style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).disabled(model.pane.globalSearch)
                .help(model.keyboard.hint(.favorite, tr("收藏当前文件夹")))
                .modifier(FavoriteDropZone(model: model))
            } else {
                ForEach(model.favorites, id: \.self) { url in
                    branch(FolderNode(.favorites, url), symbol: "folder.fill")
                }
            }
        }
    }

    @ViewBuilder private var places: some View {
        header(.places) { EmptyView() }.padding(.top, 10)
        if !nav.collapsed.contains(.places) {
            ForEach(SidebarPlace.all) { place in
                branch(FolderNode(.places, place.url), symbol: place.icon)
            }
        }
    }

    @ViewBuilder private var volumes: some View {
        header(.volumes, count: nav.volumes.items.count) {
            IconButton("arrow.clockwise", tr("刷新磁盘空间")) { model.refreshVolumes() }
        }.padding(.top, 10)
        if !nav.collapsed.contains(.volumes) {
            ForEach(nav.volumes.items) { disk in
                branch(FolderNode(.volumes, disk.url), symbol: disk.symbol, volume: disk)
            }
        }
    }

    private func header<Actions: View>(_ section: SidebarSection, count: Int? = nil,
                                       @ViewBuilder actions: () -> Actions) -> some View {
        let collapsed = nav.collapsed.contains(section)
        return HStack(spacing: 3) {
            Button { nav.toggle(section) } label: {
                HStack(spacing: 6) {
                    Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                        .font(.system(size: 9, weight: .bold)).frame(width: 12)
                    Text(section.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    if let count, count > 0 {
                        Text(String(count)).font(.system(size: 10.5, weight: .medium)).monospacedDigit()
                            .padding(.horizontal, 5).frame(minWidth: 18, minHeight: 16)
                            .background(.primary.opacity(0.06), in: Capsule())
                    }
                    Spacer(minLength: 0)
                }
                .foregroundStyle(.secondary).padding(.leading, 5)
                .frame(height: 29).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityLabel(section.title)
            .accessibilityValue(collapsed ? tr("已收起") : tr("已展开"))
            .contextMenu {
                if section != .tabs {
                    Button(tr("收起所有子文件夹")) {
                        revealTask?.cancel()
                        tree.collapseAll(in: section)
                    }
                    .disabled(!tree.hasExpandedFolders(in: section))
                }
            }
            actions()
        }
    }

    private func branch(_ root: FolderNode, symbol: String, volume: MountedVolume? = nil) -> some View {
        ForEach(tree.visible(root)) { node in
            SidebarFolder(model: model, node: node, symbol: node.depth == 0 ? symbol : "folder.fill",
                          volume: node.depth == 0 ? volume : nil)
                .id(node)
        }
    }

    private func reveal(in proxy: ScrollViewProxy) {
        revealTask?.cancel()
        let path = model.pane.directory
        let roots = model.favorites.map { FolderNode(.favorites, $0) }
            + SidebarPlace.all.map { FolderNode(.places, $0.url) }
            + model.volumes.map { FolderNode(.volumes, $0) }
        guard let root = DirectoryTree.bestRoot(for: path, in: roots) else {
            model.speak(tr("无法在侧边栏定位此文件夹"))
            return
        }
        nav.show(root.section)
        revealTask = Task {
            let target = await tree.reveal(path, from: root)
            guard !Task.isCancelled else { return }
            guard let target else { model.speak(tr("无法在侧边栏定位此文件夹")); return }
            await Task.yield()
            withAnimation(.easeInOut(duration: 0.22)) { proxy.scrollTo(target, anchor: .center) }
        }
    }

    private var shelf: some View {
        VStack(spacing: 0) {
            Divider().padding(.horizontal, 14)
            Button { showShelf.toggle() } label: {
                HStack(spacing: 9) {
                    Image(systemName: model.shelf.isEmpty ? "tray" : "tray.full.fill").foregroundStyle(Color.ocean)
                    Text(tr("暂存架")).fontWeight(.medium)
                    Spacer()
                    Text(String(model.shelf.count)).monospacedDigit().foregroundStyle(.secondary)
                        .font(.callout).padding(.horizontal, 6).frame(minWidth: 23, minHeight: 19)
                        .background(.primary.opacity(0.055), in: Capsule())
                }.padding(.horizontal, 21).frame(height: 45).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showShelf, arrowEdge: .trailing) { Shelf(model: model) }
        }
    }
}
private struct Shelf: View {
    @Bindable var model: Workspace
    @Environment(\.dismiss) var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(tr("暂存架")).font(.headline)
                Spacer()
                Button(tr("清空")) { model.shelf.removeAll() }.disabled(model.shelf.isEmpty)
            }
            Text(tr("从不同文件夹收集项目。暂存架只保留路径，退出时清空。"))
                .foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
            if !model.shelf.isEmpty {
                ScrollView {
                    LazyVStack {
                        ForEach(model.shelf, id: \.self) { url in
                            HStack {
                                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 21, height: 21)
                                Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle).help(url.path)
                                Spacer()
                                IconButton("xmark", tr("移出暂存架")) { model.shelf.removeAll { $0 == url } }
                            }
                        }
                    }
                }.frame(height: min(270, CGFloat(model.shelf.count) * 38))
            }
            HStack {
                Button(tr("添加选中项")) { model.collect() }.disabled(model.pane.selection.isEmpty)
                Spacer()
                Button(tr("移动到此处")) {
                    let sources = model.shelf
                    model.transfer(sources, to: model.pane, move: true) { model.shelf.removeAll { sources.contains($0) } }
                    dismiss()
                }.disabled(model.shelf.isEmpty)
                Button(tr("复制到此处")) {
                    model.transfer(model.shelf, to: model.pane, move: false)
                    dismiss()
                }.disabled(model.shelf.isEmpty).buttonStyle(.borderedProminent)
            }
        }.padding(18).frame(width: 370)
    }
}
