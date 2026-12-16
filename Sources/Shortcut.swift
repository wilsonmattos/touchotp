import AppKit
import Carbon

// The system-wide shortcut that opens the code finder for the front browser tab.
struct Shortcut: Codable, Equatable {
    var key: UInt32
    var modifiers: UInt32   // Carbon flags, as RegisterEventHotKey takes them
    var name: String

    static let standard = Shortcut(key:UInt32(kVK_ANSI_O),modifiers:UInt32(controlKey | optionKey),name:"O")
    private static let store = "shortcut"
    static var saved: Shortcut {
        get { UserDefaults.standard.data(forKey:store).flatMap { try? JSONDecoder().decode(Shortcut.self,from:$0) } ?? standard }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue),forKey:store) }
    }
    var text: String {
        [(controlKey,"⌃"),(optionKey,"⌥"),(shiftKey,"⇧"),(cmdKey,"⌘")]
            .filter { modifiers & UInt32($0.0) != 0 }.map(\.1).joined() + name
    }

    private static let named: [Int:String] = [
        kVK_Space:"Space",kVK_Return:"↩",kVK_ANSI_KeypadEnter:"⌤",kVK_Tab:"⇥",kVK_Delete:"⌫",kVK_ForwardDelete:"⌦",
        kVK_LeftArrow:"←",kVK_RightArrow:"→",kVK_UpArrow:"↑",kVK_DownArrow:"↓",
        kVK_Home:"↖",kVK_End:"↘",kVK_PageUp:"⇞",kVK_PageDown:"⇟"]
    private static let function = [kVK_F1,kVK_F2,kVK_F3,kVK_F4,kVK_F5,kVK_F6,kVK_F7,kVK_F8,kVK_F9,kVK_F10,
        kVK_F11,kVK_F12,kVK_F13,kVK_F14,kVK_F15,kVK_F16,kVK_F17,kVK_F18,kVK_F19,kVK_F20]

    // A shortcut is taken from every app, so refuse ones that would break typing
    // or everyday commands such as Command-C.
    static func from(_ event: NSEvent) throws -> Shortcut {
        let code = Int(event.keyCode)
        let held = event.modifierFlags
        var flags = 0
        if held.contains(.control) { flags |= controlKey }
        if held.contains(.option) { flags |= optionKey }
        if held.contains(.shift) { flags |= shiftKey }
        if held.contains(.command) { flags |= cmdKey }
        let name: String
        if let index = function.firstIndex(of:code) { name = "F\(index+1)" }
        else {
            guard flags & (controlKey | optionKey | cmdKey) != 0 else {
                throw Problem("Hold Control, Option or Command as well, or use a function key.")
            }
            guard flags != cmdKey else { throw Problem("Command with one key is used by other apps. Add Control, Option or Shift.") }
            let typed = event.charactersIgnoringModifiers?.uppercased().trimmed ?? ""
            guard let found = named[code] ?? (typed.count == 1 && typed.safeLabel ? typed : nil) else { throw Problem("That key can't be used. Try another.") }
            name = found
        }
        return Shortcut(key:UInt32(code),modifiers:UInt32(flags),name:name)
    }
}

@MainActor enum HotKey {
    static var pressed: () -> Void = {}
    static var changed: () -> Void = {}
    private(set) static var working = false
    private static var installed = false

    @discardableResult static func start(_ shortcut: Shortcut = .saved) -> Bool {
        if !installed {
            installed = otp_hotkey_handler { DispatchQueue.main.async { MainActor.assumeIsolated { HotKey.pressed() } } } == 0
        }
        working = installed && otp_hotkey_set(shortcut.key,shortcut.modifiers) == 0
        changed()
        return working
    }
    // Off while a new one is being typed, so the old one can be pressed too.
    static func pause() { otp_hotkey_clear() }
    static func change(to shortcut: Shortcut) -> Bool {
        if start(shortcut) { Shortcut.saved = shortcut; changed(); return true }
        start()
        return false
    }
}
