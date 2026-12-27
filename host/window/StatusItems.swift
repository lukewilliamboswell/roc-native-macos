// The page's items in the menu bar. They have no view in a window.

import AppKit
import HostCore

/// Where an item shows: in the menu bar, or nowhere in a run that no person sees,
/// as with alerts. The rest of the host only has its button and its menu.
@MainActor
final class StatusItemPlace {
    let button: NSButton
    private let native: NSStatusItem?
    var menu: NSMenu? { didSet { native?.menu = menu } }

    init(inMenuBar: Bool) {
        guard inMenuBar else {
            (native, button) = (nil, NSButton())
            return
        }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        guard let made = item.button else { fatal("macOS gave Ui.status_item no button") }
        (native, button) = (item, made)
    }

    /// macOS keeps the place that the person dragged the item to under this name.
    func remember(as key: String) { native?.autosaveName = key }

    func remove() {
        menu = nil
        if let native { NSStatusBar.system.removeStatusItem(native) }
    }
}

/// The icon of an item, drawn in one colour from its transparency.
@MainActor
private final class StatusIcon: PictureWaiting {
    /// The tallest icon that leaves room in every menu bar, in points.
    private static let height: CGFloat = 18

    private weak var button: NSButton?
    private let pictures = Pictures.shared
    private var asset: (name: String, file: PictureFile)?
    private var wanted: Pictures.Key?

    init(on button: NSButton) { self.button = button }

    func show(_ word: String) {
        withdraw()
        asset = nil
        if word.hasPrefix("symbol:") {
            let name = String(word.dropFirst("symbol:".count))
            guard let image = symbolImage(name) else { fatal("Ui.status_item: macOS has no symbol \(Host.quote(name))") }
            image.isTemplate = true
            button?.image = image
        } else if word.hasPrefix("asset:") {
            let name = String(word.dropFirst("asset:".count))
            switch pictures.source(name) {
            case .vector(let image): draw(image, of: image.size)
            case .pixels(let file):
                asset = (name, file)
                pictureChanged()
            case .gone:
                // The person still needs something to click.
                if button?.image == nil { button?.image = symbolImage("app.dashed") }
            case .waiting, .refused: fatal("a status item shows a person's file")
            }
        } else {
            fatal("ui-status-item: invalid icon \(Host.quote(word))")
        }
    }

    func withdraw() {
        if let wanted { pictures.withdraw(wanted, self) }
        wanted = nil
    }

    func pictureChanged() {
        guard let (name, file) = asset else { return }
        // Enough pixels for any display that the menu bar moves to.
        let size = Self.fitted(file.size)
        let key = Pictures.Key(name: name, halvings: file.halvings(toCover: size.width * 2, size.height * 2))
        if let picture = pictures.find(key) ?? pictures.larger(than: key) { draw(picture.image, of: file.size) }
        guard pictures.find(key) == nil else { return }
        wanted = key
        _ = pictures.request(key, file, for: self)
    }

    func take(_ key: Pictures.Key, _ picture: DecodedPicture) {
        wanted = nil
        draw(picture.image, of: picture.size)
    }

    func fail(_ key: Pictures.Key) { wanted = nil }

    private func draw(_ image: NSImage, of size: NSSize) {
        // Views share the original.
        guard let own = image.copy() as? NSImage else { return }
        own.size = Self.fitted(size)
        own.isTemplate = true
        button?.image = own
    }

    private static func fitted(_ size: NSSize) -> NSSize {
        let factor = min(1, height / size.height)
        return NSSize(width: size.width * factor, height: size.height * factor)
    }
}

@MainActor
final class StatusItem: NSObject {
    let node: Node
    let place: StatusItemPlace
    fileprivate(set) var key = ""
    /// Nil for an item that is pressed.
    var menu: LocalMenu? { place.menu as? LocalMenu }
    private weak var host: Host?
    private let icon: StatusIcon
    private var applied: [String: String] = [:]

    fileprivate init(_ node: Node, inMenuBar: Bool, of host: Host) {
        (self.node, self.host) = (node, host)
        place = StatusItemPlace(inMenuBar: inMenuBar)
        icon = StatusIcon(on: place.button)
        super.init()
        let button = place.button
        button.title = ""
        button.imagePosition = .imageOnly
        // The title often counts, and the items beside it should stay where they are.
        button.font = .monospacedDigitSystemFont(ofSize: NSFont.menuBarFont(ofSize: 0).pointSize, weight: .regular)
    }

    fileprivate func set(_ name: String, _ value: String) {
        // An element from a template hears its attributes twice.
        guard applied.updateValue(value, forKey: name) != value else { return }
        let button = place.button
        switch name {
        case "opens":
            guard value == "menu" else {
                place.menu = nil
                (button.target, button.action) = (self, #selector(press))
                return
            }
            let menu = LocalMenu()
            menu.delegate = host?.menuMirror
            menu.declaration = { [weak node] in node.flatMap(ContextMenuKind.declaration) }
            (button.target, button.action) = (nil, nil)
            place.menu = menu
        case "icon": icon.show(value)
        case "label":
            button.toolTip = value
            // VoiceOver would name the item from the text beside its icon.
            button.setAccessibilityTitle(value)
            button.cell?.setAccessibilityTitle(value)
        case "title":
            // The menu bar has one line.
            var line = value
            for end in ["\r\n", "\n", "\r"] { line = line.replacingOccurrences(of: end, with: " ") }
            button.title = line
            button.imagePosition = line.isEmpty ? .imageOnly : .imageLeading
            button.setAccessibilityValue(line)
            button.cell?.setAccessibilityValue(line)
        case "key":
            key = value
            place.remember(as: value)
        default: fatal("ui-status-item: unknown attribute \(Host.quote(name))")
        }
    }

    /// The menu closes while the item is still there, and nothing that AppKit sends later is heard.
    fileprivate func leave() {
        if let root = ContextMenuKind.declaration(node) { host?.menuMirror.closeLocal(root) }
        (place.button.target, place.button.action) = (nil, nil)
        icon.withdraw()
        place.remove()
    }

    @objc private func press() {
        guard let host, let id = host.route(node), let listener = node.listeners["click"] else { return }
        let owner = host.window(of: node)
        guard !host.refusesCommands(at: node) else { return host.ignore("click", .unavailable, in: owner) }
        // Click: no modifiers, not a link.
        host.send(id, listener.handler, [0, 0], sheetID: owner?.sheetID)
    }
}

@MainActor
final class StatusItems {
    private let inMenuBar: Bool
    /// In the order in which they came.
    private(set) var all: [StatusItem] = []

    init(inMenuBar: Bool) { self.inMenuBar = inMenuBar }

    subscript(_ node: Node) -> StatusItem? { all.first { $0.node === node } }

    func mount(_ node: Node, of host: Host) {
        let item = StatusItem(node, inMenuBar: inMenuBar, of: host)
        all.append(item)
        for (name, value) in node.attrs { set(node, name, value) }
    }

    func set(_ node: Node, _ name: String, _ value: String?) {
        guard let item = self[node] else { return }
        let value = value ?? ""
        if name == "key", all.contains(where: { $0 !== item && $0.key == value }) {
            fatal("two Ui.status_item have the key \(Host.quote(value)): give each its own")
        }
        item.set(name, value)
    }

    func remove(_ node: Node) {
        guard let index = all.firstIndex(where: { $0.node === node }) else { return }
        all.remove(at: index).leave()
    }
}
