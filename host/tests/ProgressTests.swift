import AppKit
@testable import HostTestSupport
@testable import RocHost

@MainActor
enum ProgressTests {
    static let cases: [Case] = [
        Case("ProgressTests.bar") { try exercise("progress") },
        Case("ProgressTests.spinner") { try exercise("spinner") },
        Case("ProgressTests.barMotion") { try exerciseMotion(.bar) },
        Case("ProgressTests.spinnerMotion") { try exerciseMotion(.spinning) },
        Case("ProgressTests.countedSpinnerAccessibility") {
            let host = HostSplitTests.makeHost()
            defer { host.stop() }
            host.apply([0] + AlertTests.elem("ui-spinner", 1, in: 0)
                       + AlertTests.attr("label", "Loaded items", at: 1) + AlertTests.attr("progress", "3/8", at: 1))
            let view = try require(host.node(1).view, "Expected a mounted progress indicator.")
            let exposed = try require(NSAccessibility.unignoredDescendant(of: view) as? NSAccessibilityProtocol,
                                      "Expected an accessible counted spinner.")
            try check(exposed.accessibilityRole() == .progressIndicator && exposed.accessibilityLabel() == "Loaded items"
                      && (exposed.accessibilityValue() as? NSNumber)?.doubleValue == 0.375,
                      "The counted spinner must expose its label and fraction to accessibility.")
        },
        Case("ProgressTests.invalidWords") {
            for word in ["", "0", "Idle", "busy", "+1/2", "1/-2", "1/2.0", "1/inf", "1//2",
                         "1/2/3", " 1/2", "1/2\n", "٠/١", "0/01", "00/1", "0/18446744073709551616"] {
                try check(TaskProgress(indicatorWord: word) == nil, "Accepted invalid progress \(Host.quote(word)).")
            }
        },
        Case("ProgressTests.zeroTotal", fatalMessage: "ui-progress: invalid progress \"0/0\"") {
            invalid("progress", "0/0")
        },
        Case("ProgressTests.overTotal", fatalMessage: "ui-spinner: invalid progress \"5/3\"") {
            invalid("spinner", "5/3")
        },
        Case("ProgressTests.notANumber", fatalMessage: "ui-progress: invalid progress \"nan/10\"") {
            invalid("progress", "nan/10")
        },
    ]

    private static func invalid(_ kind: String, _ word: String) {
        let host = HostSplitTests.makeHost()
        defer { host.stop() }
        host.apply([0] + AlertTests.elem("ui-\(kind)", 1, in: 0) + AlertTests.attr("progress", word, at: 1))
    }

    private final class AnimationProbe: ProgressIndicator {
        private(set) var commands: [Bool] = []

        override func startAnimation(_ sender: Any?) {
            super.startAnimation(sender)
            if commands.last != true { commands.append(true) }
        }

        override func stopAnimation(_ sender: Any?) {
            super.stopAnimation(sender)
            // AppKit also stops inactive indicators during mode changes.
            if commands.last == true { commands.append(false) }
        }
    }

    private static func exerciseMotion(_ style: NSProgressIndicator.Style) throws {
        let host = HostSplitTests.makeHost()
        defer { host.stop() }
        let content = try require(host.primaryWindow.window.contentView, "Expected window content.")
        let notifications = NotificationCenter()
        var reduced = true
        let view = AnimationProbe(style: style, reduceMotion: { reduced }, notifications: notifications)
        view.setAccessibilityLabel("Working")
        view.apply(.indeterminate)
        content.addSubview(view)
        try check(view.commands.isEmpty && view.isDisplayedWhenStopped && view.alphaValue == 1,
                  "A mounted busy indicator should be visible without starting under Reduce Motion.")
        let exposed = try AccessibilityProbe.element(view).get()
        try check(exposed.hasPrefix("(busy-indicator \"Working\""),
                  "Reduce Motion changed the busy indicator's accessibility.")

        func changePreference(to value: Bool, expecting commands: [Bool]) throws {
            reduced = value
            notifications.post(name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
            HostSplitTests.waitUntil { view.commands == commands }
            try check(view.commands == commands, "A preference change should control native animation.")
        }

        try changePreference(to: false, expecting: [true])
        try changePreference(to: true, expecting: [true, false])
        try check(view.isDisplayedWhenStopped && view.isIndeterminate,
                  "Stopping animation should preserve the visible busy indicator.")
        try changePreference(to: false, expecting: [true, false, true])
        view.apply(.determinate(completed: 3, total: 8))
        try check(view.commands == [true, false, true, false] && !view.isIndeterminate,
                  "Counted progress should stop the running animation.")
        view.apply(.indeterminate)
        view.removeFromSuperview()
        try check(view.commands == [true, false, true, false, true, false],
                  "Detaching a busy indicator should stop its animation.")
        content.addSubview(view)
        view.apply(.idle)
        try check(view.commands == [true, false, true, false, true, false, true, false],
                  "Going idle after remounting should stop the animation again.")
    }

    private static func exercise(_ kind: String) throws {
        let host = HostSplitTests.makeHost()
        defer { host.stop() }
        host.apply([0] + AlertTests.elem("ui-\(kind)", 1, in: 0))
        let node = host.node(1)
        let view = try require(node.view as? NSProgressIndicator, "Expected a native progress indicator.")
        let spinner = kind == "spinner"
        try check(view.style == (spinner ? .spinning : .bar) && view.isDisplayedWhenStopped != spinner,
                  "The wrong style or stopped appearance was chosen.")
        let original = view.intrinsicContentSize
        host.primaryWindow.relayout = false
        host.setAttr(node, "label", "Upload")
        try check(view.accessibilityLabel() == "Upload", "The accessibility label should follow the app.")
        let large = "18446744073709551614/18446744073709551615"
        for word in ["idle", "indeterminate", "3/8", "idle", "0/1", large, "indeterminate", "idle"] {
            host.setAttr(node, "progress", word)
            let text = word == "indeterminate" ? "busy" : word
            try check(host.shown(node) == text && host.primaryWindow.form(node).0 == "\(kind) \"Upload\" \(text)",
                      "The spec result lost precision or the label for \(word).")
            try check(!host.primaryWindow.relayout && !view.isHidden && view.intrinsicContentSize == original,
                      "Progress changed the layout at \(word).")
            try check(view.alphaValue == (spinner && word == "idle" ? 0 : 1),
                      "Only an idle spinner should disappear.")
            try check(view.isIndeterminate == (word == "indeterminate"), "Wrong running state for \(word).")
            if word != "indeterminate" {
                let expected: (Double, Double)
                switch word {
                case "3/8": expected = (3, 8)
                case large: expected = (Double(UInt64.max - 1), Double(UInt64.max))
                default: expected = (0, 1)
                }
                try check(view.minValue == 0 && view.maxValue == expected.1 && view.doubleValue == expected.0,
                          "The indicator kept a stale range or count at \(word).")
            }
        }
        host.setAttr(node, "label", "Next task")
        try check(view.accessibilityLabel() == "Next task" && !host.primaryWindow.relayout,
                  "Renaming a progress control should update it in place.")
    }
}
