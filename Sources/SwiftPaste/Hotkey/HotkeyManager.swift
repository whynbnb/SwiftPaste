import AppKit
import Carbon

/// A global shortcut: a Carbon virtual key code plus Carbon modifier flags.
struct Hotkey: Equatable, Sendable {
    var keyCode: UInt32
    var modifiers: UInt32

    /// Default: ⌘⇧C.
    static let `default` = Hotkey(keyCode: 8, modifiers: UInt32(cmdKey | shiftKey))

    /// Converts AppKit event flags to the Carbon modifier flags the hotkey API
    /// and `UCKeyTranslate` expect.
    static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var mods: UInt32 = 0
        if flags.contains(.command) { mods |= UInt32(cmdKey) }
        if flags.contains(.shift) { mods |= UInt32(shiftKey) }
        if flags.contains(.option) { mods |= UInt32(optionKey) }
        if flags.contains(.control) { mods |= UInt32(controlKey) }
        return mods
    }

    enum Validation: Equatable {
        case ok
        case needsModifier
        /// Reserved by the system or by the panel itself; the string names it.
        case reserved(String)
    }

    /// Best-effort guard against shortcuts that would fight the system or the
    /// panel's own keys. Carbon does not report cross-app conflicts, so this is
    /// heuristic rather than authoritative.
    func validate() -> Validation {
        let cmd = modifiers & UInt32(cmdKey) != 0
        let ctrl = modifiers & UInt32(controlKey) != 0
        let opt = modifiers & UInt32(optionKey) != 0
        let shift = modifiers & UInt32(shiftKey) != 0

        // Most app shortcuts are bare ⌘<key>; require ⌃/⌥, or ⌘ together with ⇧.
        guard ctrl || opt || (cmd && shift) else { return .needsModifier }

        // Keys the panel itself uses while open.
        if keyCode == 53 { return .reserved("Esc") }
        if keyCode == 36 || keyCode == 76 { return .reserved("Return") }
        if cmd, Hotkey.digitKeyCodes.contains(keyCode) { return .reserved("⌘1–⌘9") }

        if let name = Hotkey.reservedSystem.first(
            where: { $0.keyCode == keyCode && $0.modifiers == modifiers }
        )?.name {
            return .reserved(name)
        }
        return .ok
    }

    private static let digitKeyCodes: Set<UInt32> = [18, 19, 20, 21, 23, 22, 26, 28, 25, 29]

    /// Global shortcuts macOS itself claims.
    private static let reservedSystem: [(keyCode: UInt32, modifiers: UInt32, name: String)] = [
        (12, UInt32(cmdKey | shiftKey), "⌘⇧Q"),
        (20, UInt32(cmdKey | shiftKey), "⌘⇧3"),
        (21, UInt32(cmdKey | shiftKey), "⌘⇧4"),
        (23, UInt32(cmdKey | shiftKey), "⌘⇧5"),
        (22, UInt32(cmdKey | shiftKey), "⌘⇧6"),
        (49, UInt32(controlKey | cmdKey), "⌃⌘Space"),
        (53, UInt32(cmdKey | optionKey), "⌘⌥Esc"),
        (3, UInt32(controlKey | cmdKey), "⌃⌘F"),
        (12, UInt32(controlKey | cmdKey), "⌃⌘Q"),
        (126, UInt32(controlKey), "⌃↑"),
        (125, UInt32(controlKey), "⌃↓"),
        (123, UInt32(controlKey), "⌃←"),
        (124, UInt32(controlKey), "⌃→"),
    ]
}

/// Renders a hotkey as modifier symbols plus a key glyph.
enum HotkeyDisplay {
    static func string(_ hotkey: Hotkey) -> String {
        var text = ""
        if hotkey.modifiers & UInt32(controlKey) != 0 { text += "⌃" }
        if hotkey.modifiers & UInt32(optionKey) != 0 { text += "⌥" }
        if hotkey.modifiers & UInt32(shiftKey) != 0 { text += "⇧" }
        if hotkey.modifiers & UInt32(cmdKey) != 0 { text += "⌘" }
        return text + keyLabel(keyCode: hotkey.keyCode)
    }

    /// Base glyph for a key, independent of the current modifiers.
    static func keyLabel(keyCode: UInt32) -> String {
        if let special = specialKeys[keyCode] { return special }
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else {
            return "?"
        }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        return data.withUnsafeBytes { buffer -> String in
            guard let layout = buffer.bindMemory(to: UCKeyboardLayout.self).baseAddress else {
                return "?"
            }
            var deadKeyState: UInt32 = 0
            var chars = [UniChar](repeating: 0, count: 4)
            var length = 0
            let status = UCKeyTranslate(
                layout,
                UInt16(keyCode),
                UInt16(kUCKeyActionDisplay),
                0,
                UInt32(LMGetKbdType()),
                OptionBits(kUCKeyTranslateNoDeadKeysBit),
                &deadKeyState,
                chars.count,
                &length,
                &chars
            )
            guard status == noErr, length > 0 else { return "?" }
            return String(utf16CodeUnits: chars, count: length).uppercased()
        }
    }

    private static let specialKeys: [UInt32: String] = [
        36: "↩", 76: "⌤", 48: "⇥", 49: "Space", 51: "⌫", 53: "⎋", 117: "⌦",
        115: "↖", 119: "↘", 116: "⇞", 121: "⇟",
        123: "←", 124: "→", 125: "↓", 126: "↑",
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6",
        98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12",
    ]
}

/// Global hotkey backed by Carbon's `RegisterEventHotKey`, using the shortcut
/// stored in settings (defaults to ⌘⇧C).
@MainActor
final class HotkeyManager {
    static let shared = HotkeyManager()

    var onTrigger: (() -> Void)?

    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    private let hotKeyID = EventHotKeyID(signature: OSType(0x53505054), id: 1) // 'SPPT'

    private init() {}

    func applyFromSettings() {
        if AppSettings.hotkeyEnabled {
            register(keyCode: UInt32(AppSettings.hotkeyKeyCode), modifiers: AppSettings.hotkeyModifiers)
        } else {
            unregister()
        }
    }

    func register(keyCode: UInt32, modifiers: UInt32) {
        unregister()

        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let userData = UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque())

        let handlerStatus = InstallEventHandler(
            GetApplicationEventTarget(),
            { (_, event, userData) -> OSStatus in
                guard let userData else { return noErr }
                let manager = Unmanaged<HotkeyManager>.fromOpaque(userData).takeUnretainedValue()
                var hkID = EventHotKeyID()
                GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hkID
                )
                // Carbon app event handlers run on the main thread.
                MainActor.assumeIsolated {
                    if hkID.signature == manager.hotKeyID.signature && hkID.id == manager.hotKeyID.id {
                        manager.onTrigger?()
                    }
                }
                return noErr
            },
            1,
            &eventType,
            userData,
            &handlerRef
        )
        guard handlerStatus == noErr else {
            handlerRef = nil
            return
        }

        let registerStatus = RegisterEventHotKey(
            keyCode,
            modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
        guard registerStatus == noErr else {
            // Don't keep a handler around for a shortcut that wasn't registered.
            if let handlerRef {
                RemoveEventHandler(handlerRef)
                self.handlerRef = nil
            }
            hotKeyRef = nil
            return
        }
    }

    func unregister() {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
        if let handlerRef {
            RemoveEventHandler(handlerRef)
            self.handlerRef = nil
        }
    }
}
