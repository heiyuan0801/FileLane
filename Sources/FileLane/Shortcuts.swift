import AppKit
import Observation
import FileLaneCore

struct KeyChord: Hashable, Codable {
    let key: String
    private let modifiers: UInt
    static let allowedFlags: NSEvent.ModifierFlags = [.command, .option, .control, .shift]
    var flags: NSEvent.ModifierFlags { .init(rawValue: modifiers) }
    static let empty = KeyChord("", [])

    init(_ key: String, _ flags: NSEvent.ModifierFlags = .command) {
        self.key = key.lowercased()
        modifiers = flags.intersection(Self.allowedFlags).rawValue
    }

    init(event: NSEvent) {
        let key = event.characters(byApplyingModifiers: []) ?? event.charactersIgnoringModifiers ?? ""
        self.init(key, event.modifierFlags)
    }

    var valid: Bool {
        if self == .empty { return true }
        return flags.isSubset(of: Self.allowedFlags)
            && !flags.isDisjoint(with: [.command, .control])
            && key.utf8.count == 1 && "abcdefghijklmnopqrstuvwxyz0123456789.,/;'-=[]\\".contains(key)
    }

    var display: String {
        guard !key.isEmpty else { return "—" }
        let prefix = (flags.contains(.control) ? "⌃" : "") + (flags.contains(.option) ? "⌥" : "")
            + (flags.contains(.shift) ? "⇧" : "") + (flags.contains(.command) ? "⌘" : "")
        let label: String
        switch key {
        case " ": label = tr("空格")
        case "\r": label = "↩"
        case "\u{8}": label = "⌫"
        case String(UnicodeScalar(NSUpArrowFunctionKey)!): label = "↑"
        default: label = key.uppercased()
        }
        return prefix + label
    }
}

enum ShortcutGroup: CaseIterable {
    case global, files, view, sorting, navigation, standard

    var title: String {
        switch self {
        case .global: return tr("全局快捷键")
        case .files: return tr("文件操作")
        case .view: return tr("显示")
        case .sorting: return tr("排序")
        case .navigation: return tr("导航")
        case .standard: return tr("固定快捷键")
        }
    }
}

enum Shortcut: String, CaseIterable {
    case summon, showDesktop
    case newFile, newFolder, terminal, copyPath, collect, compress, extract, extractSelection
    case list, icons, photos, split, inspector, sidebar, hidden, refresh
    case sortName, sortModified, sortCreated, sortAccessed, sortSize, sortKind, sortExtension, reverse, foldersFirst
    case newTab, chooseFolder, favorite, previousTab, nextTab, goFolder, home
    case preview, rename, open, quickLook, trash, close, selectAll, copy, cut, paste, move, undo, redo
    case find, location, back, forward, up, settings, shortcuts, hide, hideOthers, quit, minimize, fullscreen

    var definition: (String, KeyChord, ShortcutGroup) {
        let control: NSEvent.ModifierFlags = [.command, .control]
        let shift: NSEvent.ModifierFlags = [.command, .shift]
        let option: NSEvent.ModifierFlags = [.command, .option]
        switch self {
        case .summon: return (tr("呼出 FileLane"), KeyChord("w", control), .global)
        case .showDesktop: return (tr("显示或收起 FileLane 桌面"), KeyChord("d", [.command, .control, .option]), .global)
        case .newFile: return (tr("新建文件…"), KeyChord("n"), .files)
        case .newFolder: return (tr("新建文件夹…"), KeyChord("n", shift), .files)
        case .terminal: return (tr("在终端中打开"), KeyChord("t", option), .files)
        case .copyPath: return (tr("复制路径"), KeyChord("c", option), .files)
        case .collect: return (tr("添加到暂存架"), KeyChord("s", shift), .files)
        case .compress: return (tr("压缩为 ZIP"), KeyChord("z", control), .files)
        case .extract: return (tr("解压到…"), KeyChord("e", control), .files)
        case .extractSelection: return (tr("提取所选项目…"), KeyChord("e", shift), .files)
        case .list: return (Layout.details.title, KeyChord("1"), .view)
        case .icons: return (Layout.icons.title, KeyChord("2"), .view)
        case .photos: return (Layout.photos.title, KeyChord("3"), .view)
        case .split: return (tr("切换双栏"), KeyChord("d", shift), .view)
        case .inspector: return (tr("切换预览栏"), KeyChord("p", shift), .view)
        case .sidebar: return (tr("切换侧边栏"), KeyChord("s", control), .view)
        case .hidden: return (tr("切换隐藏文件"), KeyChord(".", shift), .view)
        case .refresh: return (tr("刷新"), KeyChord("r"), .view)
        case .sortName: return (SortKey.name.title, KeyChord("1", control), .sorting)
        case .sortModified: return (SortKey.modified.title, KeyChord("2", control), .sorting)
        case .sortCreated: return (SortKey.created.title, KeyChord("3", control), .sorting)
        case .sortAccessed: return (SortKey.accessed.title, KeyChord("4", control), .sorting)
        case .sortSize: return (SortKey.size.title, KeyChord("5", control), .sorting)
        case .sortKind: return (SortKey.kind.title, KeyChord("6", control), .sorting)
        case .sortExtension: return (SortKey.fileExtension.title, KeyChord("7", control), .sorting)
        case .reverse: return (tr("反转顺序"), KeyChord("0", control), .sorting)
        case .foldersFirst: return (tr("文件夹置顶"), KeyChord("9", control), .sorting)
        case .newTab: return (tr("新建标签页"), KeyChord("t"), .navigation)
        case .chooseFolder: return (tr("选择文件夹…"), KeyChord("o", shift), .navigation)
        case .favorite: return (tr("收藏或取消收藏"), KeyChord("d"), .navigation)
        case .previousTab: return (tr("上一个标签页"), KeyChord("[", shift), .navigation)
        case .nextTab: return (tr("下一个标签页"), KeyChord("]", shift), .navigation)
        case .goFolder: return (tr("前往文件夹…"), KeyChord("g", shift), .navigation)
        case .home: return (tr("个人"), KeyChord("h", shift), .navigation)
        case .preview: return (tr("快速查看"), KeyChord(" ", []), .standard)
        case .rename: return (tr("重命名"), KeyChord("\r", []), .standard)
        case .open: return (tr("打开"), KeyChord("o"), .standard)
        case .quickLook: return (tr("快速查看"), KeyChord("y"), .standard)
        case .trash: return (tr("移到废纸篓…"), KeyChord("\u{8}"), .standard)
        case .close: return (tr("关闭标签页或窗口"), KeyChord("w"), .standard)
        case .selectAll: return (tr("全选"), KeyChord("a"), .standard)
        case .copy: return (tr("复制"), KeyChord("c"), .standard)
        case .cut: return (tr("剪切"), KeyChord("x"), .standard)
        case .paste: return (tr("粘贴"), KeyChord("v"), .standard)
        case .move: return (tr("移动到此处"), KeyChord("v", option), .standard)
        case .undo: return (tr("撤销输入"), KeyChord("z"), .standard)
        case .redo: return (tr("重做输入"), KeyChord("z", shift), .standard)
        case .find: return (tr("搜索"), KeyChord("f"), .standard)
        case .location: return (tr("输入路径"), KeyChord("l"), .standard)
        case .back: return (tr("后退"), KeyChord("["), .standard)
        case .forward: return (tr("前进"), KeyChord("]"), .standard)
        case .up: return (tr("上级文件夹"), KeyChord(String(UnicodeScalar(NSUpArrowFunctionKey)!)), .standard)
        case .settings: return (tr("设置…"), KeyChord(","), .standard)
        case .shortcuts: return (tr("键盘快捷键…"), KeyChord("/"), .standard)
        case .hide: return (tr("隐藏 FileLane"), KeyChord("h"), .standard)
        case .hideOthers: return (tr("隐藏其他应用"), KeyChord("h", option), .standard)
        case .quit: return (tr("退出 FileLane"), KeyChord("q"), .standard)
        case .minimize: return (tr("最小化"), KeyChord("m"), .standard)
        case .fullscreen: return (tr("切换全屏"), KeyChord("f", control), .standard)
        }
    }

    var title: String { definition.0 }
    var standard: KeyChord { definition.1 }
    var group: ShortcutGroup { definition.2 }
    var customizable: Bool { group != .standard }
}

extension SortKey {
    var shortcut: Shortcut {
        switch self {
        case .name: return .sortName
        case .modified: return .sortModified
        case .created: return .sortCreated
        case .accessed: return .sortAccessed
        case .size: return .sortSize
        case .kind: return .sortKind
        case .fileExtension: return .sortExtension
        }
    }
}

extension Layout {
    var title: String { tr(rawValue) }
    var shortcut: Shortcut {
        switch self {
        case .details: return .list
        case .icons: return .icons
        case .photos: return .photos
        }
    }
}

@Observable @MainActor
final class KeyboardSettings {
    private let defaults: UserDefaults
    private static let storage = "keyboardOverrides.v1"
    private(set) var changes: [String: KeyChord] = [:]
    @ObservationIgnored var prepareGlobal: ((Shortcut, KeyChord) -> String?)?
    @ObservationIgnored var didChange: (() -> Void)?

    init(defaults: UserDefaults) {
        self.defaults = defaults
        guard let data = defaults.data(forKey: Self.storage),
              let stored = try? JSONDecoder().decode([String: KeyChord].self, from: data) else { return }
        var usable = stored.filter { entry in
            guard let command = Shortcut(rawValue: entry.key), command.customizable, entry.value.valid else { return false }
            return command.group != .global || entry.value == .empty || entry.value.globalModifiers.nonzeroBitCount >= 2
        }
        // Preserve existing user bindings when upgrading from a release without global shortcuts.
        for added in [Shortcut.summon, .showDesktop] where usable[added.rawValue] == nil {
            if usable.values.contains(added.standard) { usable[added.rawValue] = .empty }
        }
        let all = Shortcut.allCases.map { usable[$0.rawValue] ?? $0.standard }.filter { $0 != .empty }
        if Set(all).count == all.count { changes = usable }
    }

    subscript(_ command: Shortcut) -> KeyChord { changes[command.rawValue] ?? command.standard }

    func hint(_ command: Shortcut, _ label: String? = nil) -> String {
        let chord = self[command]
        return (label ?? command.title) + (chord == .empty ? "" : "  " + chord.display)
    }

    @discardableResult func set(_ value: KeyChord, for command: Shortcut) -> String? {
        guard command.customizable && value.valid else { return tr("请使用 ⌘ 或 ⌃ 加字母、数字或标点。") }
        if value != .empty, let existing = Shortcut.allCases.first(where: { $0 != command && self[$0] == value }) {
            return tr("%@ 已用于“%@”", value.display, existing.title)
        }
        if command.group == .global {
            guard value == .empty || value.globalModifiers.nonzeroBitCount >= 2 else {
                return tr("全局快捷键需要至少两个修饰键。")
            }
            if let error = prepareGlobal?(command, value) { return error }
        }
        changes[command.rawValue] = value == command.standard ? nil : value
        save()
        return nil
    }

    func reset() {
        changes = [:]
        save()
    }

    private func save() {
        if changes.isEmpty { defaults.removeObject(forKey: Self.storage) }
        else { defaults.set(try? JSONEncoder().encode(changes), forKey: Self.storage) }
        didChange?()
    }
}
