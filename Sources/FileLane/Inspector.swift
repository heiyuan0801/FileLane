import SwiftUI
import FileLaneCore

struct Inspector: View {
    let model: Workspace
    let pane: Pane
    let width: CGFloat

    var body: some View {
        let selected = pane.selected
        let file = selected.count == 1 ? selected.first : nil
        let wholeMac = pane.globalSearch && selected.isEmpty
        let favorite = file?.isDirectory == true ? file?.url : (selected.isEmpty && !wholeMac ? pane.directory : nil)
        VStack(spacing: 0) {
            HStack(spacing: 3) {
                Text(file != nil ? tr("预览") : (selected.isEmpty ? tr("概览") : tr("所选项目")))
                    .font(.system(size: 14, weight: .semibold))
                Spacer()
                if let url = favorite {
                    let pinned = model.favorites.contains(url.asFolder)
                    IconButton(pinned ? "star.fill" : "star", pinned ? tr("取消收藏") : tr("添加到收藏"), active: pinned) {
                        model.toggleFavorite(url)
                    }
                }
                IconButton("xmark", model.keyboard.hint(.inspector, tr("关闭预览栏"))) { model.inspector = false }
            }.padding(.leading, 19).padding(.trailing, 11).frame(height: 54)
            ScrollView {
                VStack(spacing: 15) {
                    if let file {
                        FileInspector(model: model, file: file, width: width).id(file.url)
                    } else {
                        Overview(model: model, pane: pane, selected: selected)
                    }
                    if wholeMac {
                        Text(tr("仅显示 Spotlight 已编入索引的项目。"))
                            .font(.callout).foregroundStyle(.secondary)
                    } else {
                        location(selected: selected)
                    }
                    let disk = model.navigation.volumes.reading(for: pane)
                    if selected.isEmpty && !pane.globalSearch, let free = disk?.free ?? pane.available,
                       let total = disk?.capacity ?? pane.capacity, total > 0 {
                        StorageMeter(volume: disk?.title ?? pane.volumeName ?? pane.directory.title, free: free, total: total)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 16).padding(.bottom, 20)
            }
        }
        .background(Color.cloud.opacity(0.69))
    }

    private func location(selected: [FileItem]) -> some View {
        let single = selected.count == 1 ? selected.first?.url : nil
        let url = selected.isEmpty ? pane.directory : (single ?? pane.containingDirectory)
        let path = url?.path ?? tr("多个文件夹")
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 1) {
                Text(tr("位置")).font(.callout.weight(.semibold))
                Spacer()
                IconButton("doc.on.doc", model.keyboard.hint(.copyPath)) { model.copyPaths() }
                if let directory = pane.terminalDirectory {
                    IconButton("terminal", model.keyboard.hint(.terminal)) { model.openTerminal(at: directory) }
                }
                IconButton("arrow.up.forward.square", tr("在访达中显示")) {
                    NSWorkspace.shared.activateFileViewerSelecting(selected.isEmpty ? [pane.directory] : pane.paths)
                }
            }
            Text(path).font(.system(size: 12)).foregroundStyle(.secondary)
                .lineLimit(3).truncationMode(.middle).lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled).help(path)
        }.padding(.leading, 3)
    }
}

private struct FileInspector: View {
    let model: Workspace
    let file: FileItem
    let width: CGFloat
    @State private var details = FileDetails()

    var body: some View {
        VStack(spacing: 13) {
            Button {
                if file.isArchive || file.isDirectory { model.open(file) }
                else { model.window?.quickLook() }
            } label: {
                artwork
            }.buttonStyle(.plain).accessibilityLabel(file.isArchive || file.isDirectory ? tr("打开") : tr("快速查看"))
            Caption(title: file.name, subtitle: file.kind)
            HStack(spacing: 8) {
                Button { model.window?.quickLook() } label: {
                    Label(tr("快速查看"), systemImage: "eye").frame(maxWidth: .infinity)
                }.help(tr("快速查看（空格）"))
                if file.isArchive {
                    Button { model.browseArchive(file.url) } label: {
                        Label(tr("浏览"), systemImage: "doc.zipper").frame(maxWidth: .infinity)
                    }
                } else if file.isDirectory {
                    Button { model.open(file) } label: {
                        Label(tr("打开"), systemImage: "folder").frame(maxWidth: .infinity)
                    }
                }
            }.controlSize(.large).lineLimit(1).minimumScaleFactor(0.85)
            metadata
        }
        .task(id: file) {
            details = FileDetails()
            let task = Task.detached(priority: .utility) { await FileDetails.load(file) }
            let result = await withTaskCancellationHandler {
                await task.value
            } onCancel: { task.cancel() }
            if !Task.isCancelled { details = result }
        }
    }

    private var artwork: some View {
        let accent = ItemCategory.category(for: file).tint
        return ZStack {
            RoundedRectangle(cornerRadius: 13)
                .fill(LinearGradient(colors: [accent.opacity(0.12), accent.opacity(0.045)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
            if let text = details.excerpt {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.canvas)
                    .overlay(alignment: .topLeading) {
                        Group {
                            if let markdown = details.markdown {
                                MarkdownExcerpt(document: markdown)
                            } else {
                                Text(text).font(.system(size: 11.5, design: .monospaced)).lineSpacing(3)
                                    .foregroundStyle(Color.ink.opacity(0.89))
                            }
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(13)
                    }
                    .clipped()
                    .mask(LinearGradient(stops: [.init(color: .black, location: 0.76), .init(color: .clear, location: 1)],
                                     startPoint: .top, endPoint: .bottom))
                    .padding(.horizontal, 14).padding(.top, 13)
            } else {
                Thumbnail(url: file.url, modified: file.modified, folder: file.isDirectory || !details.canThumbnail,
                          size: file.isDirectory ? 112 : 420)
                    .id(details.canThumbnail)
                    .padding(10)
                    .shadow(color: .black.opacity(0.10), radius: 5, y: 4)
            }
        }
        .frame(height: file.isDirectory ? 136 : max(170, (width - 32) * 0.71))
        .clipShape(RoundedRectangle(cornerRadius: 13))
        .overlay(RoundedRectangle(cornerRadius: 13).stroke(accent.opacity(0.12)))
        .contentShape(Rectangle())
    }

    private var metadata: some View {
        VStack(spacing: 12) {
            if let size = file.size { info("internaldrive", tr("大小"), fileBytes(size)) }
            if let dimensions = details.dimensions { info("aspectratio", tr("尺寸"), dimensions) }
            if let duration = details.duration { info("clock", tr("时长"), duration) }
            if let pages = details.pages { info("doc.on.doc", tr("页数"), String(pages)) }
            if let encoding = details.encoding { info("textformat", tr("编码"), encoding) }
            if !file.isDirectory && !file.fileExtension.isEmpty { info("tag", tr("扩展名"), file.fileExtension.uppercased()) }
            if file.size != nil, file.created != nil || file.modified != nil { Divider() }
            ForEach([SortKey.created, .modified, .accessed], id: \.self) { key in
                if let date = file.date(for: key) {
                    info(key == .created ? "calendar" : key == .modified ? "pencil" : "clock.arrow.circlepath",
                         key.title, date.formatted(Date.FormatStyle(date: .numeric, time: .shortened)
                            .locale(AppLanguage.active.locale)))
                }
            }
        }
        .inspectorCard()
    }

    private func info(_ icon: String, _ title: String, _ value: String) -> some View {
        HStack(spacing: 7) {
            Image(systemName: icon).foregroundStyle(.tertiary).frame(width: 15)
            Text(title).foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength: 1)
            Text(value).monospacedDigit().lineLimit(1).textSelection(.enabled).help(value)
                .layoutPriority(1)
        }.font(.system(size: 12)).minimumScaleFactor(0.82)
    }
}

private struct MarkdownExcerpt: View {
    let document: MarkdownDocument

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(Array(document.blocks.prefix(14).enumerated()), id: \.offset) { _, block in
                let text = String(block.text.characters)
                switch block.style {
                case .header(let level):
                    Text(text).font(.system(size: level == 1 ? 16 : 14, weight: .semibold))
                case .code:
                    Text(text).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(.secondary)
                case .quote:
                    Text(text).foregroundStyle(.secondary)
                case .rule: Divider()
                case .body, .bullet:
                    if text.isEmpty { Color.clear.frame(height: 1) }
                    else { Text(text) }
                }
            }
        }
        .font(.system(size: 12)).lineSpacing(2)
    }
}

private struct Caption: View {
    let title: String
    let subtitle: String
    var body: some View {
        VStack(spacing: 5) {
            Text(title).font(.system(size: 16, weight: .semibold)).lineLimit(2)
                .truncationMode(.middle).textSelection(.enabled).help(title)
            Text(subtitle).font(.callout).foregroundStyle(.secondary).lineLimit(2)
        }.multilineTextAlignment(.center).frame(maxWidth: .infinity)
    }
}

private struct Overview: View {
    let model: Workspace
    let pane: Pane
    let selected: [FileItem]
    @State private var report: FileSummary?
    private var items: [FileItem] { selected.isEmpty ? pane.items : selected }

    private struct Snapshot: Equatable {
        let pane: UUID
        let version: Int
        let selection: Set<URL>
    }

    var body: some View {
        VStack(spacing: 14) {
            VStack(spacing: 9) {
                if selected.isEmpty {
                    if pane.globalSearch {
                        Image(systemName: "desktopcomputer").font(.system(size: 66, weight: .light))
                            .foregroundStyle(Color.ocean.gradient).frame(height: 92)
                    } else {
                        Thumbnail(url: pane.directory, modified: nil, folder: true, size: 100).frame(height: 94)
                            .shadow(color: Color.ocean.opacity(0.16), radius: 7, y: 4)
                    }
                    Caption(title: pane.globalSearch ? tr("这台 Mac") : pane.directory.title,
                            subtitle: pane.searching || pane.layout == .photos ? tr("筛选结果") : tr("当前文件夹"))
                } else {
                    ZStack {
                        let sample = Array(selected.prefix(3))
                        ForEach(Array(sample.enumerated()), id: \.element.id) { index, item in
                            let offset = Double(index) - Double(sample.count - 1) / 2
                            Thumbnail(url: item.url, modified: item.modified, folder: true, size: 70)
                                .padding(5).background(Color.canvas, in: RoundedRectangle(cornerRadius: 8))
                                .shadow(color: .black.opacity(0.12), radius: 3, y: 2)
                                .rotationEffect(.degrees(offset * 10)).offset(x: offset * 39)
                        }
                    }.frame(height: 96)
                    Text(tr("已选择 %@ 项", selected.count)).font(.headline)
                    Button { model.window?.quickLook() } label: {
                        Label(tr("快速查看"), systemImage: "eye").frame(maxWidth: .infinity)
                    }.controlSize(.large)
                }
            }
            if let report { breakdown(report) }
        }
        .task(id: Snapshot(pane: pane.id, version: pane.version, selection: pane.selection)) {
            let rows = items
            let task = Task.detached(priority: .utility) { try? FileSummary(items: rows) }
            let result = await withTaskCancellationHandler {
                await task.value
            } onCancel: { task.cancel() }
            if !Task.isCancelled { report = result }
        }
    }

    private func breakdown(_ summary: FileSummary) -> some View {
        let groups = ItemCategory.allCases.filter { summary.counts[$0] != nil }
        return VStack(alignment: .leading, spacing: 11) {
            HStack {
                Text(tr("项目分布")).fontWeight(.semibold)
                Spacer()
                Text(itemCount(items.count)).foregroundStyle(.secondary)
            }
            if items.count > 0 {
                GeometryReader { frame in
                    HStack(spacing: 0) {
                        ForEach(groups, id: \.self) { group in
                            let ratio = CGFloat(summary.counts[group] ?? 0) / CGFloat(max(1, items.count))
                            group.tint.frame(width: frame.size.width * ratio)
                        }
                    }.clipShape(Capsule())
                }.frame(height: 7).accessibilityHidden(true)
                ForEach(groups, id: \.self) { group in
                    HStack(spacing: 8) {
                        Circle().fill(group.tint).frame(width: 8, height: 8)
                        Text(group.title).foregroundStyle(.secondary)
                        Spacer()
                        Text(String(summary.counts[group] ?? 0)).monospacedDigit()
                    }
                }
                Divider()
            }
            HStack {
                Text(tr("文件合计")).foregroundStyle(.secondary)
                Spacer()
                Text((summary.incomplete ? "≥ " : "") + fileBytes(summary.bytes)).fontWeight(.medium)
            }.help(tr("仅合计列表中的文件，不包含文件夹内部的项目。"))
        }.font(.system(size: 12.5)).inspectorCard()
    }
}

private struct StorageMeter: View {
    let volume: String
    let free: Int64
    let total: Int64
    var body: some View {
        let ratio = min(1, max(0, 1 - Double(free) / Double(total)))
        HStack(spacing: 12) {
            ZStack {
                Circle().stroke(Color.primary.opacity(0.075), lineWidth: 4)
                Circle().trim(from: 0, to: ratio)
                    .stroke(ratio > 0.9 ? Color.orange : Color.ocean, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Image(systemName: "internaldrive.fill").font(.system(size: 15)).foregroundStyle(.secondary)
            }.frame(width: 37, height: 37)
            VStack(alignment: .leading, spacing: 4) {
                Text(volume).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
                Text(tr("%@ 可用，共 %@", fileBytes(free), fileBytes(total)))
                    .font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 0)
        }.inspectorCard()
    }
}

private extension View {
    func inspectorCard() -> some View {
        padding(14).frame(maxWidth: .infinity)
            .background(Color.canvas.opacity(0.82), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.07)))
            .shadow(color: .black.opacity(0.018), radius: 3, y: 2)
    }
}

private extension ItemCategory {
    var title: String {
        switch self {
        case .folders: return tr("文件夹")
        case .documents: return tr("文稿")
        case .images: return tr("图片")
        case .media: return tr("影音")
        case .archives: return tr("压缩包")
        case .other: return tr("其他")
        }
    }
    var tint: Color {
        switch self {
        case .folders: return .ocean
        case .documents: return .teal
        case .images: return .orange
        case .media: return .purple
        case .archives: return .pink
        case .other: return .gray
        }
    }
}
