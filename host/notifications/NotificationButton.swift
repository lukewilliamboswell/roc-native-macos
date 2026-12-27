/// A button that macOS shows with a notification.
struct NotificationButton: Equatable, Sendable {
    /// The app's own name for it.
    var id: String, label: String
}

/// macOS knows a group of buttons by one name and gives back the name of the button that
/// was pressed. Both names hold what they stand for, so nothing else has to be kept: a
/// notification of an earlier run says which buttons it needs.
enum NotificationButtons {
    /// No name of Apple's begins like this, whatever the app calls its buttons.
    private static let beginning = "buttons "

    /// Each text comes after its length in bytes.
    static func name(_ buttons: [NotificationButton]) -> String {
        var name = beginning
        for button in buttons {
            for text in [button.id, button.label] { name += "\(text.utf8.count):\(text)" }
        }
        return name
    }

    /// Nil for a name that this did not make.
    static func read(_ name: String) -> [NotificationButton]? {
        guard name.hasPrefix(beginning) else { return nil }
        var rest = Array(name.utf8)[...].dropFirst(beginning.utf8.count), texts: [String] = []
        while !rest.isEmpty {
            let digits = rest.prefix { $0 != UInt8(ascii: ":") }
            guard let count = Int(String(decoding: digits, as: UTF8.self)), count >= 0, rest.count - digits.count > count else { return nil }
            rest = rest.dropFirst(digits.count + 1)
            texts.append(String(decoding: rest.prefix(count), as: UTF8.self))
            rest = rest.dropFirst(count)
        }
        guard texts.count % 2 == 0 else { return nil }
        return (0..<texts.count / 2).map { NotificationButton(id: texts[2 * $0], label: texts[2 * $0 + 1]) }
    }
}
