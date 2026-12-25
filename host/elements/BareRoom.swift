import AppKit

/// Fields without a bezel stand in a box of the app's, one below the other, so their text starts at one
/// place and they are equally high. AppKit keeps more room around the text of some of them than around that of
/// a text field. The host has that room lie outside the edge by which it places a control, as AppKit does with a shadow.
/// A field with a background keeps the room, because the background fills it.
struct BareRoom {
    let top, leading, bottom: CGFloat
    /// How much higher the text stands by the line that AppKit names. For the smaller tokens it names
    /// one that is not under the text.
    let line: CGFloat

    static let none = BareRoom(top: 0, leading: 0, bottom: 0, line: 0)

    static func comboBox(_ size: NSControl.ControlSize) -> BareRoom {
        switch size {
        case .mini: BareRoom(top: 1, leading: 4, bottom: 1, line: 1)
        case .small: BareRoom(top: 1, leading: 5, bottom: 1, line: 1)
        default: BareRoom(top: 1, leading: 6, bottom: 3, line: 1)
        }
    }

    static func tokenField(_ size: NSControl.ControlSize) -> BareRoom {
        switch size {
        case .mini: BareRoom(top: 3, leading: 5, bottom: 2, line: 1)
        case .small: BareRoom(top: 3, leading: 5, bottom: 1, line: 2)
        default: BareRoom(top: 2, leading: 5, bottom: 2, line: 2)
        }
    }

    func beside(_ usual: NSEdgeInsets, _ direction: NSUserInterfaceLayoutDirection) -> NSEdgeInsets {
        let mirrored = direction == .rightToLeft
        return NSEdgeInsets(top: usual.top + top, left: usual.left + (mirrored ? 0 : leading), bottom: usual.bottom + bottom, right: usual.right + (mirrored ? leading : 0))
    }
}
