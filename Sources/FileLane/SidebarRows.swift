import SwiftUI
import FileLaneCore

struct TabRow: View {
    let model: Workspace
    let tab: BrowserTab
    @State private var hover = false

    var body: some View {
        let active = tab === model.tab
        return HStack(spacing: 4) {
            Button { model.select(tab) } label: {
                HStack(spacing: 9) {
                    let icon = tab.active.searching ? "magnifyingglass" : (tab.second == nil ? "folder.fill" : "rectangle.split.2x1.fill")
                    Image(systemName: icon).font(.system(size: 12, weight: .medium))
                        .foregroundStyle(active ? .white : Color.ocean).frame(width: 23, height: 23)
                        .background(active ? Color.ocean : Color.ocean.opacity(0.095), in: RoundedRectangle(cornerRadius: 6))
                    Text(tab.active.globalSearch ? tr("这台 Mac") : tab.active.directory.title)
                        .font(.system(size: 13, weight: active ? .semibold : .medium))
                        .lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                }.frame(height: 37).contentShape(Rectangle())
            }.buttonStyle(.plain)
            if model.tabs.count > 1 && (hover || active) {
                Button { model.close(tab) } label: {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .medium)).frame(width: 22, height: 28)
                }
                .buttonStyle(.plain).foregroundStyle(.secondary).help(tr("关闭标签页"))
                .accessibilityLabel(tr("关闭标签页"))
            }
        }
        .padding(.leading, 8).padding(.trailing, 6)
        .background(active ? Color.ocean.opacity(0.13) : .primary.opacity(hover ? 0.055 : 0),
                    in: RoundedRectangle(cornerRadius: 9))
        .onHover { hover = $0 }.help(tab.active.directory.path)
        .contextMenu {
            Button(tr("复制标签页")) { model.newTab(tab.active.directory) }
            if !tab.active.globalSearch {
                FolderCommands(model: model, directory: tab.active.directory)
            }
            Divider()
            Button(tr("关闭标签页")) { model.close(tab) }
        }
    }
}

struct SidebarFolder: View {
    let model: Workspace
    let node: FolderNode
    let symbol: String
    let volume: MountedVolume?
    @State private var hover = false

    private var tree: DirectoryTree { model.navigation.tree }
    private var current: Bool { !model.pane.globalSearch && model.pane.directory.path == node.url.path }
    private var expanded: Bool { tree.expanded(node) }
    private var favorite: Bool { node.section == .favorites && node.depth == 0 }
    private var label: String {
        if let volume { return volume.title }
        if node.section == .places && node.depth == 0 && node.url.path == NSHomeDirectory() { return tr("个人目录") }
        return node.url.title
    }
    private var inset: CGFloat { CGFloat(min(5, node.depth)) * 13 }
    private var rowHeight: CGFloat { volume == nil ? 29 : 57 }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if favorite {
                row.modifier(FavoriteDropZone(model: model, folder: node.url))
            } else {
                row
            }
            if let status = tree.status(node) { feedback(status) }
        }
        .padding(.vertical, volume == nil ? 0 : 2)
    }

    private var row: some View {
        HStack(spacing: 2) {
            Button { tree.toggle(node) } label: {
                Image(systemName: expanded ? "chevron.down" : "chevron.right")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(current || hover ? Color.ocean : Color.secondary.opacity(0.78))
                    .frame(width: 19, height: rowHeight).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(expanded ? tr("收起文件夹") : tr("展开文件夹"))
            .accessibilityLabel(expanded ? tr("收起“%@”", label) : tr("展开“%@”", label))
            Button { model.pane.go(node.url) } label: {
                HStack(spacing: 8) {
                    icon
                    if let volume {
                        VolumeLabel(disk: volume, current: current)
                    } else {
                        Text(label).font(.system(size: 13, weight: current ? .semibold : .regular))
                            .foregroundStyle(current ? Color.ocean : Color.ink.opacity(0.91))
                            .lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 0)
                        if favorite {
                            Image(systemName: "line.3.horizontal")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.secondary.opacity(hover ? 0.94 : 0.45))
                                .help(tr("拖动调整收藏顺序"))
                        } else if current {
                            Circle().fill(Color.ocean).frame(width: 5, height: 5)
                        }
                    }
                }
                .frame(maxWidth: .infinity, minHeight: rowHeight, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onKeyPress(.rightArrow) { tree.expand(node); return .handled }
            .onKeyPress(.leftArrow) { tree.collapse(node); return .handled }
            .accessibilityLabel(label)
            .accessibilityValue(volume?.capacityText ?? node.url.path)
            .help(tooltip)
        }
        .padding(.leading, inset + 2).padding(.trailing, 9)
        .overlay(alignment: .leading) {
            if node.depth > 0 {
                Rectangle().fill(Color.secondary.opacity(0.19)).frame(width: 1)
                    .padding(.leading, inset - 2).allowsHitTesting(false)
            }
        }
        .background {
            let shape = RoundedRectangle(cornerRadius: volume == nil ? 7 : 9)
            if volume != nil {
                shape.fill(Color.canvas.opacity(0.55))
                shape.strokeBorder(Color.primary.opacity(0.06))
            }
            shape.fill(current ? Color.ocean.opacity(0.11) : .primary.opacity(hover ? 0.057 : 0))
        }
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .contextMenu { commands }
    }

    private var icon: some View {
        let color: Color = volume?.network == true ? .teal : .ocean
        return Image(systemName: symbol)
            .font(.system(size: volume == nil ? 14.5 : 17, weight: .medium))
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(color.opacity(node.depth == 0 ? 1 : 0.78))
            .frame(width: volume == nil ? 18 : 21)
    }

    private var tooltip: String {
        if let volume { return volume.title + "\n" + volume.capacityText + "\n" + node.url.path }
        return node.url.path + (favorite ? "\n" + tr("拖动调整收藏顺序") : "")
    }

    @ViewBuilder private func feedback(_ status: DirectoryTree.Status) -> some View {
        HStack(spacing: 6) {
            switch status {
            case .reading:
                ProgressView().controlSize(.mini)
                Text(tr("正在读取…"))
            case .empty:
                Text(tr("没有子文件夹"))
            case .failed:
                Image(systemName: "exclamationmark.triangle")
                Text(tr("无法读取")).lineLimit(1)
                Spacer(minLength: 0)
                Button(tr("重试")) { tree.refresh(node) }.buttonStyle(.link)
            }
        }
        .font(.callout).foregroundStyle(.secondary)
        .padding(.leading, min(54, inset) + 31).padding(.trailing, 8).frame(minHeight: 26)
    }

    @ViewBuilder private var commands: some View {
        Button(tr("在新标签页中打开")) { model.newTab(node.url) }
        Button(tr("在另一栏打开")) {
            if let other = model.tab.opposite { other.go(node.url) }
            else { model.tab.split(model.defaults, target: node.url) }
        }
        Divider()
        Button(expanded ? tr("收起文件夹") : tr("展开文件夹")) { tree.toggle(node) }
        if expanded { Button(tr("刷新子文件夹")) { tree.refresh(node) } }
        if volume != nil { Button(tr("刷新磁盘空间")) { model.refreshVolumes() } }
        Divider()
        if favorite {
            Button(tr("上移")) { model.moveFavorite(node.url, by: -1) }
                .disabled(model.favorites.first == node.url)
            Button(tr("下移")) { model.moveFavorite(node.url, by: 1) }
                .disabled(model.favorites.last == node.url)
        }
        Button(model.favorites.contains(node.url) ? tr("取消收藏") : tr("添加到收藏")) {
            model.toggleFavorite(node.url)
        }
        Divider()
        FolderCommands(model: model, directory: node.url)
    }
}

private struct VolumeLabel: View {
    let disk: MountedVolume
    let current: Bool

    private var name: some View {
        HStack(spacing: 4) {
            Text(disk.title).font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(current ? Color.ocean : Color.ink)
                .lineLimit(1).truncationMode(.middle)
            if disk.readOnly {
                Image(systemName: "lock.fill").font(.system(size: 9)).foregroundStyle(.secondary)
                    .help(tr("只读"))
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ViewThatFits(in: .horizontal) {
                if let fraction = disk.usedFraction {
                    HStack(spacing: 4) {
                        name.fixedSize()
                        Spacer(minLength: 0)
                        Text(fraction, format: .percent.precision(.fractionLength(0)))
                            .monospacedDigit().font(.system(size: 10.5, weight: .medium)).fixedSize()
                            .foregroundStyle(fraction >= 0.9 ? Color.orange : Color.secondary)
                            .help(tr("已用空间"))
                    }
                }
                name
            }
            if let fraction = disk.usedFraction {
                GeometryReader { geo in
                    let color: Color = fraction >= 0.95 ? .red : fraction >= 0.9 ? .orange : .ocean
                    Capsule().fill(Color.primary.opacity(0.10))
                        .overlay(alignment: .leading) {
                            Capsule().fill(color.gradient).frame(width: geo.size.width * fraction)
                        }
                }.frame(height: 4)
            }
            ViewThatFits(in: .horizontal) {
                Text(disk.capacityText).fixedSize()
                Text(disk.availableText).lineLimit(1).minimumScaleFactor(0.85)
            }
            .font(.system(size: 10.8)).monospacedDigit().foregroundStyle(.secondary)
        }
    }
}
