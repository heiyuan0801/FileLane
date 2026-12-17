import AppKit
import SwiftUI
import FileLaneCore

/// Recreate localized AppKit controls without losing the workspace, history,
/// archive index, or current selections held by the models.
struct LocalizedContent<Content: View>: View {
    let workspace: Workspace
    @ViewBuilder let content: () -> Content
    var body: some View {
        content().environment(\.locale, workspace.language.resolved.locale)
            .id(workspace.language)
    }
}

enum SettingsPage { case general, integration, shortcuts }

@Observable @MainActor
final class SettingsState {
    var page: SettingsPage = .general
    var recording: Shortcut?
    var feedback: String?
    var filter = ""
    var confirmReset = false

    func stop() {
        recording = nil
        feedback = nil
    }

    func capture(_ event: NSEvent, keyboard: KeyboardSettings) -> Bool {
        guard let recording, event.type == .keyDown else { return false }
        guard !event.isARepeat else { return true }
        switch event.keyCode {
        case 53: stop()
        case 51, 117:
            keyboard.set(.empty, for: recording)
            stop()
        default:
            feedback = keyboard.set(KeyChord(event: event), for: recording)
            if feedback == nil { stop() }
        }
        return true
    }
}

final class SettingsWindow: NSWindow, NSWindowDelegate {
    private let state = SettingsState()
    private unowned let model: Workspace

    init(_ workspace: Workspace) {
        model = workspace
        super.init(contentRect: .init(x: 0, y: 0, width: 600, height: 660),
                   styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        title = tr("设置")
        tabbingMode = .disallowed
        isReleasedWhenClosed = false
        contentMinSize = NSSize(width: 525, height: 410)
        let state = state
        let host = NSHostingView(rootView: LocalizedContent(workspace: workspace) {
            SettingsView(model: workspace, state: state)
        })
        host.sizingOptions = []
        contentView = host
        delegate = self
        center()
    }

    func show(_ page: SettingsPage) {
        state.page = page
        state.filter = ""
        state.stop()
        makeKeyAndOrderFront(nil)
    }

    func captureRegisteredKey(_ chord: KeyChord) -> Bool {
        guard let recording = state.recording else { return false }
        state.feedback = model.keyboard.set(chord, for: recording)
        if state.feedback == nil { state.stop() }
        return true
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        state.capture(event, keyboard: model.keyboard) || super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown && state.capture(event, keyboard: model.keyboard) { return }
        super.sendEvent(event)
    }

    func windowDidResignKey(_ notification: Notification) { state.stop() }
    func windowWillClose(_ notification: Notification) {
        state.stop()
        model.settingsWindow = nil
    }
}

private struct SettingsView: View {
    let model: Workspace
    @Bindable var state: SettingsState
    @FocusState private var searchFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            Picker(tr("设置"), selection: $state.page) {
                Label(tr("通用"), systemImage: "gearshape").tag(SettingsPage.general)
                Label(tr("桌面与系统"), systemImage: "desktopcomputer").tag(SettingsPage.integration)
                Label(tr("快捷键"), systemImage: "keyboard").tag(SettingsPage.shortcuts)
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: 458).padding(.vertical, 16)
            .onChange(of: state.page) { state.stop() }
            Divider()
            if state.page == .general { general }
            else if state.page == .integration { integration }
            else { keyEditor }
        }
        .tint(.ocean)
    }

    private var general: some View {
        @Bindable var preferences = model
        return Form {
            Section {
                Picker(selection: Binding(get: { model.language }, set: model.setLanguage)) {
                    ForEach(AppLanguage.allCases, id: \.self) { language in
                        Text(language.title).tag(language)
                    }
                } label: { Label(tr("语言"), systemImage: "globe") }
                Picker(selection: Binding(get: { model.theme }, set: { model.applyTheme($0) })) {
                    ForEach(Workspace.themes, id: \.self) { theme in Text(tr(theme)).tag(theme) }
                } label: { Label(tr("外观"), systemImage: "circle.lefthalf.filled") }
            } header: { Text(tr("界面")) }
            FolderAssociationSection(association: model.folderAssociation)
            Section {
                Toggle(isOn: Binding(get: { model.pane.hidden }, set: { if $0 != model.pane.hidden { model.toggleHidden() } })) {
                    Label(tr("显示隐藏文件"), systemImage: "eye")
                }
                Toggle(isOn: Binding(get: { model.inspector }, set: { value in
                    if value && !model.roomForInspector { model.toggleInspector() }
                    else { model.inspector = value }
                })) { Label(tr("显示预览栏"), systemImage: "sidebar.right") }
            } header: { Text(tr("浏览")) }
            Section {
                Picker(tr("默认排序"), selection: Binding(get: { model.defaultOrder.key }, set: { key in
                    model.defaultOrder = FileOrder(key: key, ascending: key.defaultAscending,
                                                   foldersFirst: model.defaultOrder.foldersFirst)
                })) {
                    ForEach(SortKey.allCases, id: \.self) { key in Text(key.title).tag(key) }
                }
                Picker(tr("顺序"), selection: $preferences.defaultOrder.ascending) {
                    Text(model.defaultOrder.key.direction(true)).tag(true)
                    Text(model.defaultOrder.key.direction(false)).tag(false)
                }
                Toggle(tr("文件夹置顶"), isOn: $preferences.defaultOrder.foldersFirst)
            } header: { Text(tr("排序")) }
              footer: { Text(tr("已单独设置排序的文件夹会保留原有设置。")) }
            HStack {
                Label(tr("键盘快捷键"), systemImage: "keyboard")
                Spacer()
                Button(tr("自定义…")) { state.page = .shortcuts }
            }
        }.formStyle(.grouped)
    }

    private var integration: some View {
        @Bindable var desktop = model.desktop
        let keys = model.hotKeys
        return Form {
            Section {
                HStack {
                    Toggle(isOn: Binding(get: { desktop.enabled }, set: { desktop.setEnabled($0, show: false) })) {
                        Label(tr("FileLane 桌面模式"), systemImage: "desktopcomputer")
                    }
                    Button(tr("查看桌面")) { desktop.present() }.disabled(!desktop.enabled)
                }
                HStack {
                    Image(systemName: "folder").foregroundStyle(Color.ocean)
                    Text(desktop.root.path).truncationMode(.middle).lineLimit(1).help(desktop.root.path)
                    Spacer()
                    Menu(tr("选择文件夹…")) {
                        Button(tr("使用当前文件夹")) { desktop.setRoot(model.pane.directory) }
                        Button(tr("使用系统桌面")) { desktop.setRoot(DesktopController.systemDesktop) }
                        Divider()
                        Button(tr("选择其他文件夹…")) { desktop.chooseRoot() }
                    }.fixedSize()
                }
                HStack {
                    Toggle(tr("显示磁盘容量"), isOn: $desktop.showVolumes)
                    Spacer()
                    Slider(value: $desktop.iconSize, in: 48...96, step: 8) { Text(tr("图标大小")) }
                        .frame(width: 186)
                    Text(String(Int(desktop.iconSize))).monospacedDigit().frame(width: 25)
                }
            } header: {
                Text(tr("FileLane 桌面"))
            } footer: {
                Text(tr("双击桌面文件夹进入 FileLane。按 Esc 收起前台桌面，点右上角电源按钮退出。系统桌面和文件不会被移动。"))
            }
            Section {
                Toggle(isOn: Binding(get: { keys.enabled }, set: { keys.setEnabled($0); state.stop() })) {
                    Label(tr("启用全局快捷键"), systemImage: "keyboard")
                }
                ForEach([Shortcut.summon, Shortcut.showDesktop], id: \.self) { command in
                    HStack {
                        if keys.enabled && model.keyboard[command] != .empty && (command == .summon || desktop.enabled) {
                            Image(systemName: keys.active.contains(command) ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                .foregroundStyle(keys.active.contains(command) ? Color.green : Color.orange)
                                .accessibilityLabel(keys.active.contains(command) ? tr("已注册") : tr("注册失败"))
                        }
                        row(command)
                    }
                    if keys.enabled && model.keyboard[command] != .empty && (command == .summon || desktop.enabled)
                        && !keys.active.contains(command) {
                        HStack {
                            Text(tr("无法注册 %@，请换一组快捷键。", model.keyboard[command].display))
                                .foregroundStyle(.orange)
                            Button(tr("重试")) { keys.refresh() }
                        }
                    }
                }
            } header: {
                Text(tr("全局快捷键"))
            } footer: {
                Text(state.feedback ?? (state.recording == nil
                    ? tr("FileLane 运行时可在其他应用中呼出主窗口。桌面快捷键仅在桌面模式下生效。")
                    : tr("按下组合键，Esc 取消，Delete 清除。")))
                    .foregroundStyle(state.feedback == nil ? Color.secondary : Color.orange)
            }
            Section {
                HStack {
                    Label(tr("访达右键服务"), systemImage: "cursorarrow.click.2")
                    Spacer()
                    Button(tr("在访达中试用")) { model.openInFinder(model.pane.directory) }
                }
                Text(tr("在访达中右键点文件夹，选“服务 → 在 FileLane 中打开”。右键点文件，选“服务 → 在 FileLane 中定位”。"))
                    .fixedSize(horizontal: false, vertical: true)
                Text(tr("若未显示，请到系统设置的“键盘 → 键盘快捷键 → 服务 → 文件和文件夹”中勾选。"))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } header: { Text(tr("访达")) }
        }.formStyle(.grouped)
    }

    private var keyEditor: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(tr("搜索命令或快捷键"), text: $state.filter)
                    .textFieldStyle(.plain).focused($searchFocused)
                    .onChange(of: searchFocused) { if searchFocused { state.stop() } }
                    .onExitCommand { state.filter = "" }
                if !state.filter.isEmpty {
                    Button { state.filter = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel(tr("清空搜索"))
                }
            }.padding(.horizontal, 10).frame(height: 30)
            .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 8))
            .padding(.horizontal, 20).padding(.vertical, 10)
            Divider()
            let matches = Shortcut.allCases.filter { shortcut in
                state.filter.isEmpty || shortcut.title.localizedStandardContains(state.filter)
                    || shortcut.group.title.localizedStandardContains(state.filter)
                    || model.keyboard[shortcut].display.localizedStandardContains(state.filter)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if matches.isEmpty {
                        Text(tr("没有匹配的命令")).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity).padding(32)
                    }
                    ForEach(ShortcutGroup.allCases, id: \.self) { group in
                        let commands = matches.filter { $0.group == group }
                        if !commands.isEmpty {
                            Text(group.title).font(.callout.weight(.semibold)).foregroundStyle(.secondary)
                                .padding(.top, 16).padding(.bottom, 6)
                            ForEach(commands, id: \.self) { command in
                                row(command)
                                if command != commands.last { Divider().opacity(0.5) }
                            }
                        }
                    }
                }.padding(.horizontal, 24).padding(.bottom, 20)
            }
            .background(Color.canvas)
            Divider()
            HStack(spacing: 12) {
                Text(state.feedback ?? (state.recording != nil
                    ? tr("按下组合键，Esc 取消，Delete 清除。")
                    : tr("点击快捷键即可更改。固定快捷键不可更改。")))
                    .foregroundStyle(state.feedback == nil ? Color.secondary : Color.orange)
                    .font(.callout).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if state.recording != nil {
                    Button(tr("取消")) { state.stop() }
                } else {
                    Button(tr("全部恢复默认")) { state.confirmReset = true }
                        .disabled(model.keyboard.changes.isEmpty)
                }
            }.padding(.horizontal, 20).frame(minHeight: 57)
            .alert(tr("恢复所有默认快捷键？"), isPresented: $state.confirmReset) {
                Button(tr("取消"), role: .cancel) {}
                Button(tr("恢复默认"), role: .destructive) { model.keyboard.reset() }
            }
        }
    }

    private func row(_ command: Shortcut) -> some View {
        let active = state.recording == command
        let chord = model.keyboard[command]
        return HStack(spacing: 8) {
            Text(command.title).lineLimit(1)
            Spacer()
            Button {
                searchFocused = false
                state.stop()
                if !active { state.recording = command }
            } label: {
                Text(active ? tr("按下组合键…") : chord.display).font(.system(size: 13, weight: .medium))
                    .frame(minWidth: 90).padding(.horizontal, 8).frame(height: 25)
                    .background(active ? Color.ocean : Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 6))
                    .foregroundStyle(active ? Color.white : Color.ink)
            }
            .buttonStyle(.plain).disabled(!command.customizable)
            .accessibilityLabel(command.title).accessibilityValue(chord.display)
            Group {
                if !command.customizable {
                    Image(systemName: "lock").foregroundStyle(.tertiary)
                } else if chord != command.standard {
                    Button {
                        state.stop()
                        state.feedback = model.keyboard.set(command.standard, for: command)
                    } label: { Image(systemName: "arrow.counterclockwise") }
                    .buttonStyle(.plain).help(tr("恢复默认")).accessibilityLabel(tr("恢复默认"))
                } else { Color.clear }
            }.frame(width: 24, height: 24)
        }.frame(height: 36)
    }
}

extension Workspace {
    func showSettings(_ page: SettingsPage = .general) {
        if settingsWindow == nil { settingsWindow = SettingsWindow(self) }
        settingsWindow?.show(page)
    }

    func rebuildMenu() {
        guard window != nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            NSApp.mainMenu = self.mainMenu()
        }
    }
}

private struct FolderAssociationSection: View {
    let association: FolderAssociation
    @State private var pending: FolderAssociation.Change?

    var body: some View {
        Section {
            Toggle(isOn: Binding(get: { association.enabled }, set: { value in
                pending = association.request(enable: value)
            })) {
                Label(tr("默认用 FileLane 打开文件夹"), systemImage: "folder.badge.gearshape")
            }
            .toggleStyle(.switch)
            .disabled(!association.available || association.changing)
            HStack(spacing: 8) {
                if association.changing {
                    ProgressView().controlSize(.small)
                    Text(tr("正在等待系统确认…"))
                } else if !association.available {
                    Text(tr("请从 FileLane 应用包启动后设置。"))
                } else {
                    Text(tr("当前默认应用 · %@", association.current?.title ?? tr("未知")))
                        .help(association.current?.url.path ?? "")
                    Spacer()
                    if association.enabled, let target = association.restoreTarget,
                       target.identifier != FolderApplication.finderID {
                        Button(tr("恢复为访达")) { pending = association.request(enable: false, finder: true) }
                    }
                }
            }.font(.callout).foregroundStyle(.secondary)
            if let issue = association.issue {
                Label(issue, systemImage: "info.circle").foregroundStyle(.secondary).font(.callout)
            }
        } header: {
            Text(tr("打开文件夹"))
        } footer: {
            Text(tr("仅影响按系统默认方式打开的普通文件夹。不会替换桌面或 Dock，其他应用仍可指定访达。"))
                .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear { association.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            association.refresh()
        }
        .alert(tr("更改文件夹的默认应用？"),
               isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
               presenting: pending) { change in
            Button(tr("改用“%@”", change.target.title)) {
                Task { await association.apply(change) }
            }
            Button(tr("取消"), role: .cancel) {}
        } message: { change in
            Text(tr("将默认应用从“%@”改为“%@”。macOS 可能会再次要求确认。",
                    change.before?.title ?? tr("未知"), change.target.title) +
                 (association.enabled ? "" : "\n" + tr("关闭此开关即可恢复原来的应用。")))
        }
    }
}
