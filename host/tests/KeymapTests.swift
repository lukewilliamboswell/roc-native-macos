@MainActor
enum KeymapTests {
    static let cases: [Case] = [
        Case("KeymapTests.namedAndPhysicalCodes") {
            try check(Keymap.namedKeys[76] == "Enter", "The keypad Enter key did not decode.")
            try check(Keymap.keyCode(126) == "ArrowUp", "The named arrow key code did not decode.")
            try check(Keymap.keyCode(45) == "KeyN", "The physical N key code did not decode.")
            try check(Keymap.keyCode(29) == "Digit0", "The physical 0 key code did not decode.")
            try check(Keymap.keyCode(.max).isEmpty, "An unknown code unexpectedly has a name.")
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
