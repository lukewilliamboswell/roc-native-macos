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
        let mods: UInt8  // Ctrl 1, Alt 2, Shift 4, Meta 8, Primary 16
        package let key: String

        func shortcutScope(inText: Bool) -> DocumentShortcutScope {
            commandModifiers & 8 != 0 || (!inText && mods & 1 != 0) ? .immediate : .afterResponder
        }

        package var commandModifiers: UInt8 {
            (mods | ((mods & 16) >> 1)) & 15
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
            var mods: UInt8 = 0
            let letters: [(UInt8, UInt8)] = [(UInt8(ascii: "C"), 1), (UInt8(ascii: "A"), 2), (UInt8(ascii: "S"), 4), (UInt8(ascii: "M"), 8), (UInt8(ascii: "P"), 16)]
            for (offset, (letter, bit)) in letters.enumerated() {
                let c = b[i + 2 + offset]
                if c == letter { mods |= bit } else if c != UInt8(ascii: "-") { bad() }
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
        let composing = flags & 32 != 0
        if !composing {
            let candidates = entries.filter { entry in
                (!entry.outside || !inText) && (shortcutScope == nil || entry.shortcutScope(inText: inText) == shortcutScope)
            }
            for e in candidates where Keymap.modsMatch(e, flags) && Keymap.keyMatches(e.key, key) {
                return (e.mods, e.key, e.prevent, e.commandModifiers & 9 != 0 || shortcutScope == .afterResponder)
            }
            for e in candidates where Keymap.modsMatch(e, flags) && Keymap.physicalMatches(e.key, key, code) {
                return (e.mods, e.key, e.prevent, e.commandModifiers & 9 != 0 || shortcutScope == .afterResponder)
            }
        }
        if shortcutScope != .afterResponder, let outside = every, !(outside && inText) { return (flags & 15, key, false, false) }
        return nil
    }

    /// Ctrl, Alt and Meta compare exactly; Shift too, except for a chord of
    /// one punctuation or symbol scalar.
    package static func modsMatch(_ e: Entry, _ flags: UInt8) -> Bool {
        let ignoreShift = isPunctuationOrSymbol(e.key)
        let mask: UInt8 = ignoreShift ? 1 | 2 | 8 : 15
        return e.commandModifiers & mask == flags & mask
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
        let shifted = flags & 4 != 0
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
        if flags & 1 != 0, let withoutShift {
            typed = withControl(withoutShift, shifted: shifted)
        } else if shifted, flags & 10 == 8, let withoutShift {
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
