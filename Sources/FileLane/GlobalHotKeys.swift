import AppKit
import Carbon.HIToolbox
import Observation
import FileLaneCore

extension KeyChord {
    var globalModifiers: UInt32 {
        var bits = 0
        if flags.contains(.command) { bits |= cmdKey }
        if flags.contains(.option) { bits |= optionKey }
        if flags.contains(.control) { bits |= controlKey }
        if flags.contains(.shift) { bits |= shiftKey }
        return UInt32(bits)
    }

    // Match the unmodified symbol used by the shortcut recorder. In particular,
    // do not assume W is always at the ANSI W position (e.g. French keyboards).
    var globalCode: UInt32? {
        guard valid, self != .empty else { return nil }
        let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource().takeRetainedValue()
        guard let data = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let bytes = Unmanaged<CFData>.fromOpaque(data).takeUnretainedValue()
        return withExtendedLifetime(source) {
            guard let pointer = CFDataGetBytePtr(bytes) else { return nil }
            let layout = UnsafeRawPointer(pointer).assumingMemoryBound(to: UCKeyboardLayout.self)
            for code in UInt16(0)...UInt16(kVK_ANSI_Grave) {
                var state: UInt32 = 0
                var count = 0
                var character: UniChar = 0
                let status = UCKeyTranslate(layout, code, UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                                            OptionBits(kUCKeyTranslateNoDeadKeysMask), &state, 1, &count, &character)
                if status == noErr, count == 1, String(utf16CodeUnits: &character, count: 1).lowercased() == key {
                    return UInt32(code)
                }
            }
            return nil
        }
    }
}

/// Carbon delivers just the combinations we own. No keyboard tap or input monitoring.
@MainActor
final class HotKeyRegistry {
    static let signature: OSType = 0x574A4B59 // WJKY
    private struct Binding {
        let chord: KeyChord
        let code: UInt32
        let id: UInt32
        let ref: EventHotKeyRef
    }
    private var handler: EventHandlerRef?
    private var keys: [Shortcut: Binding] = [:]
    private var serial: UInt32 = 0
    var perform: (Shortcut) -> Void = { _ in }

    private func install() -> Bool {
        if handler != nil { return true }
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        return InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let context, let event else { return OSStatus(eventNotHandledErr) }
            var key = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID), nil,
                                           MemoryLayout<EventHotKeyID>.size, nil, &key)
            guard status == noErr else { return status }
            return MainActor.assumeIsolated {
                let registry = Unmanaged<HotKeyRegistry>.fromOpaque(context).takeUnretainedValue()
                return registry.handle(key) ? noErr : OSStatus(eventNotHandledErr)
            }
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler) == noErr
    }

    func handle(_ key: EventHotKeyID) -> Bool {
        guard key.signature == Self.signature, let command = keys.first(where: { $0.value.id == key.id })?.key
        else { return false }
        perform(command)
        return true
    }

    func current(_ command: Shortcut) -> KeyChord? { keys[command]?.chord }
    func identifier(_ command: Shortcut) -> EventHotKeyID? {
        keys[command].map { EventHotKeyID(signature: Self.signature, id: $0.id) }
    }

    func remove(_ command: Shortcut) {
        if let old = keys.removeValue(forKey: command) { UnregisterEventHotKey(old.ref) }
    }

    func replace(_ command: Shortcut, with chord: KeyChord) -> Bool {
        if chord == .empty { remove(command); return true }
        guard command.group == .global, chord.globalModifiers.nonzeroBitCount >= 2,
              let code = chord.globalCode, install() else { return false }
        if let old = keys[command], old.chord == chord, old.code == code { return true }
        serial &+= 1
        var ref: EventHotKeyRef?
        let id = EventHotKeyID(signature: Self.signature, id: serial)
        guard RegisterEventHotKey(code, chord.globalModifiers, id, GetApplicationEventTarget(),
                                  OptionBits(kEventHotKeyExclusive), &ref) == noErr, let ref else { return false }
        // Hold the original binding until the new one has actually been acquired.
        remove(command)
        keys[command] = Binding(chord: chord, code: code, id: serial, ref: ref)
        return true
    }

    func stop() {
        for key in Array(keys.keys) { remove(key) }
        if let handler { RemoveEventHandler(handler); self.handler = nil }
    }

    deinit {
        for key in keys.values { UnregisterEventHotKey(key.ref) }
        if let handler { RemoveEventHandler(handler) }
    }
}

@Observable @MainActor
final class GlobalHotKeys {
    let registry = HotKeyRegistry()
    private let defaults: UserDefaults
    private(set) var enabled: Bool
    private(set) var active = Set<Shortcut>()
    @ObservationIgnored private weak var workspace: Workspace?

    init(defaults: UserDefaults) {
        self.defaults = defaults
        enabled = defaults.object(forKey: "globalHotKeys") as? Bool ?? true
    }

    func start(_ model: Workspace) {
        workspace = model
        registry.perform = { [weak model] command in
            guard let model else { return }
            if let settings = model.settingsWindow, settings.isKeyWindow,
               settings.captureRegisteredKey(model.keyboard[command]) { return }
            if command == .showDesktop { model.desktop.toggleFront() }
            else { model.bringForward() }
        }
        model.keyboard.prepareGlobal = { [weak self] command, chord in
            guard let self, self.wants(command) else { return nil }
            return self.registry.replace(command, with: chord) ? nil : tr("无法注册 %@，请换一组快捷键。", chord.display)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(layoutChanged),
                                               name: NSTextInputContext.keyboardSelectionDidChangeNotification, object: nil)
        refresh()
    }

    func setEnabled(_ value: Bool) {
        enabled = value
        defaults.set(value, forKey: "globalHotKeys")
        refresh()
    }

    private func wants(_ key: Shortcut) -> Bool {
        enabled && (key == .summon || workspace?.desktop.enabled == true)
    }

    @objc private func layoutChanged() { refresh(reset: true) }

    func refresh(reset: Bool = false) {
        guard let workspace else { return }
        if reset { registry.stop() }
        // Release previously acquired keys before reassigning them on a bulk reset.
        for command in [Shortcut.summon, .showDesktop] where registry.current(command) != workspace.keyboard[command] {
            registry.remove(command)
        }
        var acquired = Set<Shortcut>()
        for command in [Shortcut.summon, .showDesktop] {
            let chord = workspace.keyboard[command]
            guard wants(command), chord != .empty, registry.replace(command, with: chord) else {
                registry.remove(command)
                continue
            }
            acquired.insert(command)
        }
        if active != acquired {
            active = acquired
            workspace.rebuildMenu()
        }
    }

    func stop() {
        NotificationCenter.default.removeObserver(self)
        workspace?.keyboard.prepareGlobal = nil
        workspace = nil
        registry.stop()
        active = []
    }
}
