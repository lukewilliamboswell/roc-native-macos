@testable import HostCore
@testable import HostTestSupport

@MainActor
enum KeymapTests {
    static let cases: [Case] = [
        Case("KeymapTests.specCharactersAndPhysicalPositions") {
            let capital = Keymap.specKey("x", flags: 4)
            try check(capital.name == "X" && capital.characters == "X" && capital.ignoringModifiers == "X" &&
                      capital.code == "KeyX" && capital.keyCode == 7, "Shift-X did not type a capital X at KeyX.")
            let slash = Keymap.specKey("/", flags: 8)
            try check(slash.name == "/" && slash.characters == "/" && slash.code == "Slash" && slash.keyCode == 44,
                      "Command-Slash lost its ANSI key position.")
            let question = Keymap.specKey("/", flags: 4)
            try check(question.name == "?" && question.ignoringModifiers == "?" && question.code == "Slash",
                      "Shift-Slash did not translate to a question mark.")
            let control = Keymap.specKey("a", flags: 1)
            try check(control.characters == "\u{1}" && control.ignoringModifiers == "a" && control.name == "a",
                      "Control-A confused characters with the logical key.")
        },
        // What AppKit gives for the same keys of a keyboard with the ANSI layout.
        Case("KeymapTests.specKeysTypeWhatAKeyboardTypes") {
            let control: UInt8 = 1, option: UInt8 = 2, shift: UInt8 = 4, command: UInt8 = 8
            for (modifiers, keys) in [
                (command, [("z", "z", "z"), ("/", "/", "/")]),
                (command | shift, [("z", "z", "Z"), ("/", "/", "?"), ("2", "2", "@")]),
                (control, [("z", "\u{1A}", "z"), ("[", "\u{1B}", "["), ("\\", "\u{1C}", "\\"), ("]", "\u{1D}", "]"),
                           ("-", "\u{1F}", "-"), ("2", "2", "2"), ("6", "6", "6"), ("/", "/", "/")]),
                (control | shift, [("z", "\u{1A}", "Z"), ("[", "\u{1B}", "{"), ("\\", "\u{1C}", "|"), ("]", "\u{1D}", "}"),
                                   ("-", "\u{1F}", "_"), ("2", "\0", "@"), ("6", "\u{1E}", "^"), ("/", "/", "?")]),
            ] {
                // Command and Option change nothing in what Control types.
                for more in modifiers & control == 0 ? [0] : [0, command, option, command | option] {
                    for (name, typed, shifted) in keys {
                        let key = Keymap.specKey(name, flags: modifiers | more)
                        try check(key.characters == typed && key.ignoringModifiers == shifted && key.name == shifted,
                                  "The key \(name) with the modifiers \(modifiers | more) is \(key).")
                    }
                }
            }
        },

        Case("KeymapTests.namedAndPhysicalCodes") {
            try check(Keymap.namedKeys[76] == "Enter", "The keypad Enter key did not decode.")
            try check(Keymap.keyCode(126) == "ArrowUp", "The named arrow key code did not decode.")
            try check(Keymap.keyCode(45) == "KeyN", "The physical N key code did not decode.")
            try check(Keymap.keyCode(29) == "Digit0", "The physical 0 key code did not decode.")
            try check(Keymap.keyCode(.max).isEmpty, "An unknown code unexpectedly has a name.")
        },
        Case("KeymapTests.findsTheChordsOfAMenuKey") {
            let names = ["k", "K", "1", "!", "/", "?", "=", "+", "-", ".", " ", "Enter", "Escape", "ArrowUp", "F5", "Backspace", "Tab", "é", "Ж", "§", "Space"]
            for name in names {
                for mods in ["-----", "----P", "C---P", "-AS-P", "--S-P", "---M-", "--S--"] {
                    let map = Keymap("pa\(mods)\(name.utf8.count):\(name)"), entry = map.entries[0]
                    let keys = Keymap.menuKeys(of: entry)
                    try check(!keys.isEmpty, "The chord \(mods) \(name) types no menu key.")
                    for key in keys {
                        try check(!map.chords(down: true).isDisjoint(with: Keymap.chords(typing: key)),
                                  "A search for the menu key \(key) misses the chord \(mods) \(name).")
                    }
                    // The rule itself, asked for every key that a menu item can have.
                    for other in names {
                        for flags in UInt8(0)..<16 {
                            let typed = Keymap.specKey(name, flags: flags).ignoringModifiers
                            let equivalent = Keymap.specKey(other, flags: 0).ignoringModifiers
                            let shadows = Keymap.modsMatch(entry, flags) && Keymap.keyMatches(equivalent, typed)
                            try check(shadows == keys.contains(Keymap.MenuKey(equivalent, flags: flags)),
                                      "The chord \(mods) \(name) and a menu item with \(other) and \(flags) \(shadows ? "are" : "are not") the same key.")
                        }
                    }
                }
            }
        },
        Case("KeymapTests.primaryIsCommand") {
            let shortcut = Keymap("pa----P1:k")
            let heard = try require(shortcut.match(key: "K", code: "KeyK", flags: 8, inText: false),
                                    "The primary shortcut missed Command-K.")
            try check(heard.mods == 16 && heard.key == "k" && heard.prevent, "The key payload did not retain Primary.")
            try check(shortcut.match(key: "k", code: "KeyK", flags: 1, inText: false) == nil,
                      "Control-K matched the primary shortcut.")
            let ctrlPrimary = Keymap("paC---P1:k")
            try check(ctrlPrimary.match(key: "k", code: "KeyK", flags: 9, inText: false)?.mods == 17,
                      "Explicit Control was lost when paired with Primary.")
        },
        Case("KeymapTests.shortcutModifiers") {
            let shortcut = Keymap("pa---M-1:n")
            let heard = try require(shortcut.match(key: "N", code: "KeyN", flags: 8, inText: false),
                                    "The shortcut missed Command-N.")
            try check(heard.mods == 8 && heard.key == "n" && heard.prevent, "The decoded chord was incorrect.")
            try check(shortcut.match(key: "n", code: "KeyN", flags: 8 | 4, inText: false) == nil,
                      "Command-Shift-N matched a Command-N shortcut.")
            try check(shortcut.match(key: "n", code: "KeyN", flags: 1, inText: false) == nil,
                      "Control-N matched a Command-N shortcut.")
            let allModifiers = Keymap("koCASM-1:1")
            let physical = try require(allModifiers.match(key: "¡", code: "Digit1", flags: 15, inText: false),
                                       "The shortcut missed a physical key with all four modifiers.")
            try check(physical.mods == 15 && !physical.prevent, "The combined modifier mask or default policy was incorrect.")
            try check(allModifiers.match(key: "¡", code: "Digit1", flags: 15, inText: true) == nil,
                      "An outside-only shortcut matched inside text entry.")
        },
    ]
}
