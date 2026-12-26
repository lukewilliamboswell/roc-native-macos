/// Wire modifier bits shared by keymaps, menu keys, and event flags.
package struct KeyModifiers: OptionSet, Hashable, Sendable {
    package let rawValue: UInt8

    package init(rawValue: UInt8) { self.rawValue = rawValue }

    package static let control = KeyModifiers(rawValue: 1)
    package static let option = KeyModifiers(rawValue: 2)
    package static let shift = KeyModifiers(rawValue: 4)
    package static let command = KeyModifiers(rawValue: 8)
    package static let primary = KeyModifiers(rawValue: 16)
    package static let composing = KeyModifiers(rawValue: 32)
    package static let all: KeyModifiers = [.control, .option, .shift, .command]
    package static let withoutShift: KeyModifiers = [.control, .option, .command]
}

/// The phase in which a window shortcut may hear its chord.
package enum DocumentShortcutScope {
    case immediate
    case afterResponder
}

/// A decoded keymap: `(p|k)(a|o)(C|-)(A|-)(S|-)(M|-)(P|-)<len>:<key>` entries,
/// then an optional `a*` or `o*` (every).
package struct Keymap {
    package struct Entry {
        let prevent: Bool
        let outside: Bool
        let mods: KeyModifiers
        package let key: String

        func shortcutScope(inText: Bool) -> DocumentShortcutScope {
            KeyModifiers(rawValue: commandModifiers).contains(.command) || (!inText && mods.contains(.control)) ? .immediate : .afterResponder
        }

        package var commandModifiers: UInt8 {
            var resolved = mods.intersection(.all)
            if mods.contains(.primary) { resolved.insert(.command) }
            return resolved.rawValue
        }
    }

    package var entries: [Entry] = []
    /// `every`, and whether it is restricted to outside text entry.
    package var every: Bool?

    package init(_ encoded: String) {
        let b = Array(encoded.utf8)
        var i = 0
        func bad() -> Never { fatal("malformed keymap \(encoded)") }
        while i < b.count {
            if b.count - i == 2, b[i + 1] == UInt8(ascii: "*") {
                switch b[i] {
                case UInt8(ascii: "a"): every = false
                case UInt8(ascii: "o"): every = true
                default: bad()
                }
                return
            }
            guard b.count - i >= 9 else { bad() }
            let prevent: Bool
            switch b[i] { case UInt8(ascii: "p"): prevent = true; case UInt8(ascii: "k"): prevent = false; default: bad() }
            let outside: Bool
            switch b[i + 1] { case UInt8(ascii: "a"): outside = false; case UInt8(ascii: "o"): outside = true; default: bad() }
            var mods: KeyModifiers = []
            let letters: [(UInt8, KeyModifiers)] = [
                (UInt8(ascii: "C"), .control),
                (UInt8(ascii: "A"), .option),
                (UInt8(ascii: "S"), .shift),
                (UInt8(ascii: "M"), .command),
                (UInt8(ascii: "P"), .primary),
            ]
            for (offset, (letter, bit)) in letters.enumerated() {
                let c = b[i + 2 + offset]
                if c == letter { mods.insert(bit) } else if c != UInt8(ascii: "-") { bad() }
            }
            i += 7
            var length = 0
            let digitsStart = i
            while i < b.count, b[i] >= 48, b[i] <= 57 {
                length = length * 10 + Int(b[i] - 48)
                i += 1
            }
            guard i > digitsStart, i < b.count, b[i] == UInt8(ascii: ":"), !(b[digitsStart] == 48 && i - digitsStart > 1) else { bad() }
            i += 1
            guard i + length <= b.count else { bad() }
            entries.append(Entry(prevent: prevent, outside: outside, mods: mods, key: String(decoding: b[i..<i + length], as: UTF8.self)))
            i += length
        }
    }

    /// The chord this map hears for an event, whether it prevents the event's
    /// default, and whether the app bound it as a command. A key that types, or
    /// one that the map hears because it hears every key, is no command. Nil
    /// when the map hears nothing.
    package func match(key: String, code: String, flags: UInt8, inText: Bool,
               shortcutScope: DocumentShortcutScope? = nil) -> (mods: UInt8, key: String, prevent: Bool, command: Bool)? {
        let incoming = KeyModifiers(rawValue: flags)
        if !incoming.contains(.composing), let e = entry(key: key, code: code, flags: flags, inText: inText, shortcutScope: shortcutScope) {
            let command = KeyModifiers(rawValue: e.commandModifiers)
            let isCommand = !command.isDisjoint(with: [.control, .command]) || shortcutScope == .afterResponder
            return (e.mods.rawValue, e.key, e.prevent, isCommand)
        }
        if shortcutScope != .afterResponder, let outside = every, !(outside && inText) {
            return (incoming.intersection(.all).rawValue, key, false, false)
        }
        return nil
    }

    /// The chord of this map that an event types, by its key before its position.
    package func entry(key: String, code: String, flags: UInt8, inText: Bool,
                       shortcutScope: DocumentShortcutScope? = nil) -> Entry? {
        let candidates = entries.filter { entry in
            Keymap.modsMatch(entry, flags) && (!entry.outside || !inText)
                && (shortcutScope == nil || entry.shortcutScope(inText: inText) == shortcutScope)
        }
        return candidates.first { Keymap.keyMatches($0.key, key) } ?? candidates.first { Keymap.physicalMatches($0.key, key, code) }
    }

    /// Where a handler is filed, and where an event looks for it. Two chords
    /// are equal when `keyMatches` or `physicalMatches` and `modsMatch` say
    /// that one hears the other. `match` still decides.
    package enum Chord: Hashable, Sendable {
        case every(down: Bool)
        case key(String, modifiers: UInt8, down: Bool)

        fileprivate init(_ key: String, flags: UInt8, down: Bool) {
            let name = asciiLetter(key).map { String(UnicodeScalar($0)) } ?? key
            self = .key(name, modifiers: flags & modifierMask(of: key), down: down)
        }
    }

    /// The chords that this map hears.
    package func chords(down: Bool) -> Set<Chord> {
        var found = Set(entries.lazy.filter { !$0.key.isEmpty }.map { Chord($0.key, flags: $0.commandModifiers, down: down) })
        if every != nil { found.insert(.every(down: down)) }
        return found
    }

    /// The chords under which a map can be filed that hears this event.
    package static func chords(hearing key: String, code: String, flags: UInt8, down: Bool) -> [Chord] {
        var found = [Chord(key, flags: flags, down: down), .every(down: down)]
        if asciiLetter(key) == nil, asciiDigit(key) == nil {
            for position in ["Key", "Digit"] where code.hasPrefix(position) {
                let name = String(code.dropFirst(position.count))
                if physicalMatches(name, key, code) { found.append(Chord(name, flags: flags, down: down)) }
            }
        }
        return found
    }

    /// The key and modifiers of a menu item, as AppKit has them.
    package struct MenuKey: Hashable, Sendable {
        let key: String
        let flags: UInt8

        package init(_ equivalent: String, flags: UInt8) {
            key = asciiLetter(equivalent).map { String(UnicodeScalar($0)) } ?? equivalent
            self.flags = KeyModifiers(rawValue: flags).intersection(.all).rawValue
        }
    }

    /// The menu keys that a press of this chord types. A chord of a symbol says
    /// nothing about Shift, so it has one with Shift and one without.
    package static func menuKeys(of entry: Entry) -> [MenuKey] {
        guard !entry.key.isEmpty else { return [] }
        let flags = KeyModifiers(rawValue: entry.commandModifiers)
        let variants = isPunctuationOrSymbol(entry.key) ? [flags.intersection(.withoutShift), flags.union(.shift)] : [flags]
        return variants.map {
            MenuKey(specKey(entry.key, flags: $0.rawValue).ignoringModifiers, flags: $0.rawValue)
        }
    }

    /// The chords among which are all those whose `menuKeys` have this one.
    package static func chords(typing menuKey: MenuKey) -> [Chord] {
        var names: Set<String> = [menuKey.key]
        if let symbol = symbolKeys.first(where: { $0.plain == menuKey.key || $0.shifted == menuKey.key }) {
            names.formUnion([symbol.plain, symbol.shifted])
        }
        if menuKey.key == " " { names.formUnion(["Space", "space"]) }
        names.formUnion(namedKeys.values.filter { specKey($0, flags: menuKey.flags).ignoringModifiers == menuKey.key })
        return Set(names.map { Chord($0, flags: menuKey.flags, down: true) }).map { $0 }
    }

    /// Ctrl, Alt and Meta compare exactly; Shift too, except for a chord of
    /// one punctuation or symbol scalar.
    package static func modsMatch(_ e: Entry, _ flags: UInt8) -> Bool {
        let mask = modifierMask(of: e.key)
        return e.commandModifiers & mask == flags & mask
    }

    private static func modifierMask(of key: String) -> UInt8 {
        (isPunctuationOrSymbol(key) ? KeyModifiers.withoutShift : .all).rawValue
    }

    static func isPunctuationOrSymbol(_ key: String) -> Bool {
        let scalars = key.unicodeScalars
        guard scalars.count == 1, let s = scalars.first else { return false }
        switch s.properties.generalCategory {
        case .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation,
             .initialPunctuation, .finalPunctuation, .otherPunctuation,
             .mathSymbol, .currencySymbol, .modifierSymbol, .otherSymbol:
            return true
        default:
            return false
        }
    }

    package static func asciiLetter(_ s: String) -> UInt8? {
        let b = Array(s.utf8)
        guard b.count == 1, (65...90).contains(b[0]) || (97...122).contains(b[0]) else { return nil }
        return b[0] | 0x20
    }

    static func asciiDigit(_ s: String) -> UInt8? {
        let b = Array(s.utf8)
        guard b.count == 1, (48...57).contains(b[0]) else { return nil }
        return b[0]
    }

    /// One ASCII letter compares without case; any other key exactly.
    package static func keyMatches(_ chord: String, _ key: String) -> Bool {
        if chord.isEmpty { return false }
        if let c = asciiLetter(chord) { return asciiLetter(key) == c }
        return chord == key
    }

    /// A chord of one ASCII letter or digit also hears its physical key
    /// (`KeyK`, `Digit1`) when the event's key is not an ASCII letter or digit.
    static func physicalMatches(_ chord: String, _ key: String, _ code: String) -> Bool {
        if asciiLetter(key) != nil || asciiDigit(key) != nil { return false }
        if let c = asciiLetter(chord) { return code == "Key" + String(UnicodeScalar(c - 0x20)) }
        if let d = asciiDigit(chord) { return code == "Digit" + String(UnicodeScalar(d)) }
        return false
    }

    package static let namedKeys: [UInt16: String] = [
        36: "Enter", 76: "Enter", 48: "Tab", 51: "Backspace", 53: "Escape", 117: "Delete",
        123: "ArrowLeft", 124: "ArrowRight", 125: "ArrowDown", 126: "ArrowUp",
        115: "Home", 119: "End", 116: "PageUp", 121: "PageDown",
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8",
        101: "F9", 109: "F10", 103: "F11", 111: "F12",
    ]

    /// The DOM `code` of an AppKit key code (ANSI layout positions).
    package static func keyCode(_ code: UInt16) -> String {
        if let name = codes[code] { return name }
        return namedKeys[code] ?? ""
    }

    static let codes: [UInt16: String] = {
        var table: [UInt16: String] = [:]
        let letters: [(UInt16, String)] = [
            (0, "A"), (1, "S"), (2, "D"), (3, "F"), (4, "H"), (5, "G"), (6, "Z"), (7, "X"), (8, "C"), (9, "V"),
            (11, "B"), (12, "Q"), (13, "W"), (14, "E"), (15, "R"), (16, "Y"), (17, "T"), (31, "O"), (32, "U"),
            (34, "I"), (35, "P"), (37, "L"), (38, "J"), (40, "K"), (45, "N"), (46, "M"),
        ]
        for (code, letter) in letters { table[code] = "Key" + letter }
        for key in symbolKeys { table[key.code] = key.position }
        return table
    }()

    private static let symbolKeys: [(code: UInt16, position: String, plain: String, shifted: String)] = [
        (18, "Digit1", "1", "!"), (19, "Digit2", "2", "@"), (20, "Digit3", "3", "#"),
        (21, "Digit4", "4", "$"), (23, "Digit5", "5", "%"), (22, "Digit6", "6", "^"),
        (26, "Digit7", "7", "&"), (28, "Digit8", "8", "*"), (25, "Digit9", "9", "("),
        (29, "Digit0", "0", ")"), (24, "Equal", "=", "+"), (27, "Minus", "-", "_"),
        (30, "BracketRight", "]", "}"), (33, "BracketLeft", "[", "{"), (39, "Quote", "'", "\""),
        (41, "Semicolon", ";", ":"), (42, "Backslash", "\\", "|"), (43, "Comma", ",", "<"),
        (44, "Slash", "/", "?"), (47, "Period", ".", ">"), (50, "Backquote", "`", "~"),
        (49, "Space", " ", " "),
    ]

    package struct SpecKey {
        package let name: String
        package let code: String
        package let keyCode: UInt16?
        package let characters: String
        package let ignoringModifiers: String
    }

    /// Specs use ANSI key positions and a fixed Shift mapping. Literal
    /// Unicode input does not depend on the active hardware input source.
    package static func specKey(_ word: String, flags: UInt8) -> SpecKey {
        let name = word == "Space" || word == "space" ? " " : word
        let modifiers = KeyModifiers(rawValue: flags)
        let shifted = modifiers.contains(.shift)
        let keyCode: UInt16?
        let logical: String
        let characters: String
        var withoutShift: String?
        if let letter = asciiLetter(name) {
            let upper = String(UnicodeScalar(letter - 32))
            keyCode = codes.first { $0.value == "Key" + upper }?.key
            logical = shifted ? upper : name
            characters = logical
            withoutShift = String(UnicodeScalar(letter))
        } else if let symbol = symbolKeys.first(where: { $0.plain == name || $0.shifted == name }) {
            keyCode = symbol.code
            logical = shifted ? symbol.shifted : name
            characters = logical
            withoutShift = symbol.plain
        } else {
            keyCode = name == "Enter" ? 36 : namedKeys.first { $0.value == name }?.key
            logical = name
            characters = name == "Tab" && shifted ? "\u{19}" : namedCharacters(name)
        }

        // A keyboard leaves Shift out of what it types with Control or Command.
        // What Option types depends on the keyboard's layout.
        let typed: String
        if modifiers.contains(.control), let withoutShift {
            typed = withControl(withoutShift, shifted: shifted)
        } else if shifted, modifiers.intersection([.command, .option]) == .command, let withoutShift {
            typed = withoutShift
        } else {
            typed = characters
        }
        return SpecKey(name: logical, code: keyCode.map(Self.keyCode) ?? name, keyCode: keyCode,
                       characters: typed, ignoringModifiers: characters)
    }

    private static func withControl(_ key: String, shifted: Bool) -> String {
        if let letter = asciiLetter(key) { return String(UnicodeScalar(letter & 31)) }
        switch key {
        case " ": return "\0"
        case "2" where shifted: return "\0"
        case "6" where shifted: return "\u{1E}"
        case "[": return "\u{1B}"
        case "\\": return "\u{1C}"
        case "]": return "\u{1D}"
        case "-": return "\u{1F}"
        default: return key
        }
    }

    /// The name of a key that AppKit gives as a control or function character.
    package static func keyName(character: String) -> String? {
        namedKeys.values.first { namedCharacters($0) == character }
    }

    private static func namedCharacters(_ name: String) -> String {
        switch name {
        case "Enter": return "\r"
        case "Tab": return "\t"
        case "Backspace": return "\u{7F}"
        case "Escape": return "\u{1B}"
        case "ArrowUp": return "\u{F700}"
        case "ArrowDown": return "\u{F701}"
        case "ArrowLeft": return "\u{F702}"
        case "ArrowRight": return "\u{F703}"
        case "Delete": return "\u{F728}"
        case "Home": return "\u{F729}"
        case "End": return "\u{F72B}"
        case "PageUp": return "\u{F72C}"
        case "PageDown": return "\u{F72D}"
        default:
            if name.hasPrefix("F"), let number = UInt32(name.dropFirst()), number >= 1, number <= 12,
               let scalar = UnicodeScalar(0xF703 + number) {
                return String(scalar)
            }
            return name.count == 1 ? name : ""
        }
    }
}
