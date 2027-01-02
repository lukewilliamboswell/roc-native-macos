import AppKit
import HostCore

/// Two texts that Unicode calls the same can be two keys of an app.
struct ChoiceKey: Hashable {
    let text: String

    static func == (one: ChoiceKey, other: ChoiceKey) -> Bool { one.text.utf8.elementsEqual(other.text.utf8) }
}

/// An item of a dropdown, a segment or a radio button.
struct Choice {
    let key: ChoiceKey
    let label: String

    func has(label: String) -> Bool { self.label.utf8.elementsEqual(label.utf8) }
}

/// A control with choices. It says which ones the person sees, and a click means
/// one of those, whatever the app has by then.
@MainActor
protocol ChoiceControl: NSView {
    var choosing: Choosing { get }
    var handler: ElementHandler? { get }
    var offered: [Choice] { get }
    var chosenIndex: Int? { get }
    /// Show other choices, with the parts that stay as they are.
    func offer(_ choices: [Choice])
    func choose(_ index: Int?)
}

/// Whether the person has the menu open or the mouse down in a control.
/// It stays as it is until they are done.
@MainActor
final class Choosing {
    private var depth = 0
    private(set) var interrupted = false
    /// Whether the app changed something in the meantime.
    fileprivate var missed = false

    var isActive: Bool { depth > 0 }
    func begin() { depth += 1 }
    func end() {
        depth -= 1
        if !isActive { interrupted = false }
    }

    func interrupt() {
        guard isActive else { return }
        interrupted = true
        missed = true
    }
}

extension ChoiceControl where Self: NSControl {
    var handler: ElementHandler? { target as? ElementHandler }
}

extension ChoiceControl {
    var chosen: Choice? { chosenIndex.map { offered[$0] } }

    func whileChoosing(_ perform: () -> Void) {
        guard !isHiddenOrHasHiddenAncestor else { return }
        choosing.begin()
        perform()
        choosing.end()
        handler?.host?.finishChoosing(self)
    }
}

extension Host {
    /// A key and its label take a line each.
    static func choices(_ word: String?) -> [Choice] {
        guard let word, !word.isEmpty else { return [] }
        let lines = word.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard lines.count.isMultiple(of: 2) else { fatal("the choices \(quote(word)) are not pairs of a key and a label") }
        return stride(from: 0, to: lines.count, by: 2).map { Choice(key: ChoiceKey(text: unescapedLine(lines[$0])), label: lines[$0 + 1]) }
    }

    private static func unescapedLine(_ line: String) -> String {
        guard line.utf8.contains(UInt8(ascii: "\\")) else { return line }
        var bytes: [UInt8] = [], escaped = false
        for byte in line.utf8 {
            if escaped {
                switch byte {
                case UInt8(ascii: "\\"): bytes.append(byte)
                case UInt8(ascii: "n"): bytes.append(UInt8(ascii: "\n"))
                case UInt8(ascii: "r"): bytes.append(UInt8(ascii: "\r"))
                default: fatal("a choice's key \(quote(line)) has an unknown escape")
                }
                escaped = false
            } else if byte == UInt8(ascii: "\\") {
                escaped = true
            } else {
                bytes.append(byte)
            }
        }
        if escaped { fatal("a choice's key \(quote(line)) ends in an escape") }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// The control shows the app's choices and its choice of them, or does once
    /// the person is done with it.
    func applyChoices(_ n: Node, _ control: any ChoiceControl) {
        guard !control.choosing.isActive else { return control.choosing.missed = true }
        let choices = Host.choices(n.attrs["choices"]), before = control.chosen
        reportSameKeys(choices, of: n)
        control.offer(choices)
        choose(shown(n, "value"), in: control, before: before)
    }

    func applyChoice(_ control: any ChoiceControl, _ key: String?) {
        guard !control.choosing.isActive else { return control.choosing.missed = true }
        choose(key, in: control, before: control.chosen)
    }

    /// VoiceOver hears of the choice that the control shows, and not of the others.
    private func choose(_ key: String?, in control: any ChoiceControl, before: Choice?) {
        let index = key.map(ChoiceKey.init).flatMap { key in control.offered.firstIndex { $0.key == key } }
        if control.chosenIndex != index { control.choose(index) }
        let same = switch (before, control.chosen) {
        case let (before?, after?): before.has(label: after.label)
        case (nil, nil): true
        default: false
        }
        if !same, control.window != nil { NSAccessibility.post(element: control, notification: .valueChanged) }
    }

    /// The menu has closed or the mouse is up.
    func finishChoosing(_ control: any ChoiceControl) {
        guard !control.choosing.isActive, control.choosing.missed, let n = byView[ObjectIdentifier(control)] else { return }
        control.choosing.missed = false
        applyAttr(n, "choices", n.attrs["choices"])
        sizeAsked(n)
    }

    /// AppKit can send a native action after hiding, including after a pop-up begins closing.
    func takeChoice(from control: any ChoiceControl) {
        guard let n = byView[ObjectIdentifier(control)] else { return }
        if control.isHiddenOrHasHiddenAncestor || control.choosing.interrupted {
            control.choosing.missed = true
            finishChoosing(control)
        } else if let choice = control.chosen {
            choose(n, choice)
        }
    }

    /// The person picked a choice, also if it is the one that the app has already.
    func choose(_ n: Node, _ choice: Choice) {
        edit(n, "value") { _ in choice.key.text }
    }

    /// The label can come after the choices in the page's turn, so this waits for it.
    private func reportSameKeys(_ choices: [Choice], of n: Node) {
        var seen = Set<ChoiceKey>(minimumCapacity: choices.count)
        guard let twice = choices.first(where: { !seen.insert($0.key).inserted }) else { return }
        post { [weak n] in
            guard let n, let view = n.view else { return }
            let kind = String((n.name ?? "ui-control").dropFirst(3)).replacingOccurrences(of: "-", with: " ")
            fputs("roc-native-macos: two choices of the \(kind) \(Host.quote(view.accessibilityLabel() ?? "")) have the key \(Host.quote(twice.key.text)), so the app can't tell which one is picked\n", __stderrp)
        }
    }
}
