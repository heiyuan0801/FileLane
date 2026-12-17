import AppKit
import XCTest
@testable import FileLane
import FileLaneCore

final class ShortcutTests: XCTestCase {
    private func preferences() throws -> UserDefaults {
        let domain = "FileLaneShortcuts.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        addTeardownBlock { UserDefaults(suiteName: domain)?.removePersistentDomain(forName: domain) }
        return defaults
    }

    @MainActor func testDefaultsAreUniqueAndCustomizableCommandsHaveUsableKeys() async throws {
        let defaults = try preferences()
        let keyboard = KeyboardSettings(defaults: defaults)
        let assigned = Shortcut.allCases.map { keyboard[$0] }
        XCTAssertEqual(assigned.count, Set(assigned).count)
        XCTAssertFalse(assigned.contains(.empty))
        for command in Shortcut.allCases where command.customizable {
            XCTAssertTrue(keyboard[command].valid, command.title)
            XCTAssertNil(keyboard.set(command.standard, for: command))
        }
        XCTAssertTrue(keyboard.changes.isEmpty)
        XCTAssertEqual(keyboard[.terminal].display, "⌥⌘T")
        XCTAssertEqual(keyboard[.sortSize].display, "⌃⌘5")
        XCTAssertEqual(keyboard[.shortcuts].display, "⌘/")
        XCTAssertEqual(SortKey.allCases.map(\.shortcut).count, Set(SortKey.allCases.map(\.shortcut)).count)
    }

    @MainActor func testRefusesConflictsAndPersistsUnbindingAndReset() async throws {
        let defaults = try preferences()
        let keyboard = KeyboardSettings(defaults: defaults)
        var updated = 0
        keyboard.didChange = { updated += 1 }
        XCTAssertNotNil(keyboard.set(.empty, for: .copy))
        XCTAssertNotNil(keyboard.set(KeyChord("s", [.shift]), for: .terminal))
        XCTAssertNotNil(keyboard.set(KeyChord("c"), for: .terminal))
        XCTAssertNotNil(keyboard.set(keyboard[.sortCreated], for: .sortModified))
        XCTAssertEqual(updated, 0)
        let newKey = KeyChord("K", [.option, .command])
        XCTAssertNil(keyboard.set(newKey, for: .terminal))
        XCTAssertNil(keyboard.set(.empty, for: .split))
        XCTAssertEqual(updated, 2)
        let restored = KeyboardSettings(defaults: defaults)
        XCTAssertEqual(restored[.terminal], newKey)
        XCTAssertEqual(restored[.split], .empty)
        XCTAssertEqual(restored.hint(.split), Shortcut.split.title)
        XCTAssertNotNil(restored.set(newKey, for: .list))
        restored.reset()
        XCTAssertEqual(KeyboardSettings(defaults: defaults)[.terminal], Shortcut.terminal.standard)
        XCTAssertTrue(KeyboardSettings(defaults: defaults).changes.isEmpty)
    }

    @MainActor func testRecordingEscapeAndDeleteOnlyApplyWhileArmed() async throws {
        _ = NSApplication.shared
        let keyboard = KeyboardSettings(defaults: try preferences())
        func key(_ code: UInt16) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                          windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                                          isARepeat: false, keyCode: code))
        }
        let state = SettingsState()
        XCTAssertFalse(state.capture(try key(51), keyboard: keyboard))
        state.recording = .split
        XCTAssertTrue(state.capture(try key(53), keyboard: keyboard))
        XCTAssertEqual(keyboard[.split], Shortcut.split.standard)
        XCTAssertNil(state.recording)
        state.recording = .split
        XCTAssertTrue(state.capture(try key(51), keyboard: keyboard))
        XCTAssertEqual(keyboard[.split], .empty)
        XCTAssertNil(state.recording)
    }

    @MainActor func testMenusAndContextMenuUseSameBindingsInAllLanguages() async throws {
        _ = NSApplication.shared
        let original = AppLanguage.active
        defer { AppLanguage.active = original }
        let model = Workspace(start: FileManager.default.temporaryDirectory, defaults: try preferences())
        let newKey = KeyChord("k", [.option, .command])
        XCTAssertNil(model.keyboard.set(newKey, for: .terminal))
        for language in [AppLanguage.simplified, .english, .traditional, .japanese] {
            model.setLanguage(language)
            XCTAssertEqual(model.defaults.string(forKey: "language"), language.rawValue)
            let main = model.mainMenu()
            let file = try XCTUnwrap(main.item(withTitle: tr("文件"))?.submenu)
            let context = model.contextualMenu()
            for menu in [file, context] {
                let command = try XCTUnwrap(menu.item(withTitle: Shortcut.terminal.title))
                XCTAssertEqual(command.keyEquivalent, newKey.key)
                XCTAssertEqual(command.keyEquivalentModifierMask, newKey.flags)
            }
            let view = try XCTUnwrap(main.item(withTitle: tr("显示"))?.submenu)
            for menu in [view, context] {
                let sort = try XCTUnwrap(menu.item(withTitle: tr("排序方式"))?.submenu)
                for key in SortKey.allCases {
                    let action = try XCTUnwrap(sort.item(withTitle: key.title))
                    XCTAssertEqual(action.keyEquivalent, model.keyboard[key.shortcut].key)
                    XCTAssertEqual(action.keyEquivalentModifierMask, model.keyboard[key.shortcut].flags)
                }
            }
        }
    }
}
