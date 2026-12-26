import AppKit
import HostCore

@MainActor
enum Menus {
    private(set) static var standard: StandardBar?

    enum StandardSlot: String, CaseIterable {
        case app, file, edit, view, window, help
    }

    struct StandardBar {
        let bar: NSMenu
        let slots: [StandardSlot: Slot]
        let items: [ObjectIdentifier: MenuBarDump.Label]
        /// The standing items, in menu order.
        var standing: [NSMenuItem] = []
        var development: DevelopmentMenuItem?
        var find: NSMenuItem?
        var sidebar: NSMenuItem?
        var inspector: NSMenuItem?

        /// There while a window has what they act on.
        func isOptional(_ item: NSMenuItem) -> Bool { item === find || item === sidebar || item === inspector }
    }

    struct Slot {
        let menu: NSMenu
        let anchor: NSMenuItem?
        var afterAnchor = false
    }

    static var appName: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String) ?? ProcessInfo.processInfo.processName
    }

    static func buildStandardBar(delegate: AppDelegate) {
        let bar = HostMenuBar()
        let application = addMenu(to: bar, title: appName)
        add(to: application, title: "About \(appName)", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)))
        application.addItem(.separator())
        let services = addMenu(to: application, title: "Services")
        application.addItem(.separator())
        add(to: application, title: "Hide \(appName)", action: #selector(NSApplication.hide(_:)), key: "h")
        add(to: application, title: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), key: "h", modifiers: NSEvent.ModifierFlags.command.rawValue | NSEvent.ModifierFlags.option.rawValue)
        add(to: application, title: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)))
        application.addItem(.separator())
        add(to: application, title: "Quit \(appName)", action: #selector(NSApplication.terminate(_:)), key: "q")

        let file = addMenu(to: bar, title: "File")
        add(to: file, title: "Close Window", action: #selector(NSWindow.performClose(_:)), key: "w")

        let edit = addMenu(to: bar, title: "Edit")
        add(to: edit, title: "Undo", action: #selector(MenuUndoActions.undo(_:)), key: "z")
        add(to: edit, title: "Redo", action: #selector(MenuUndoActions.redo(_:)), key: "z", modifiers: NSEvent.ModifierFlags.command.rawValue | NSEvent.ModifierFlags.shift.rawValue)
        edit.addItem(.separator())
        add(to: edit, title: "Cut", action: #selector(NSText.cut(_:)), key: "x")
        add(to: edit, title: "Copy", action: #selector(NSText.copy(_:)), key: "c")
        add(to: edit, title: "Paste", action: #selector(NSText.paste(_:)), key: "v")
        add(to: edit, title: "Delete", action: #selector(NSText.delete(_:)))
        add(to: edit, title: "Select All", action: #selector(NSText.selectAll(_:)), key: "a")
        let find = edit.addItem(withTitle: "Find…", action: #selector(HostWindow.findInToolbar(_:)), keyEquivalent: "")
        find.isHidden = true

        let view = addMenu(to: bar, title: "View")
        var development: DevelopmentMenuItem?
        if let reloadMode = delegate.reloadMode {
            let reload = DevelopmentMenuItem(title: reloadMode.title, action: #selector(AppDelegate.reloadEngine(_:)), keyEquivalent: "r")
            reload.target = delegate
            view.addItem(reload)
            development = reload
        }
        add(to: view, title: "Show Toolbar", action: #selector(NSWindow.toggleToolbarShown(_:)), key: "t",
            modifiers: NSEvent.ModifierFlags.command.rawValue | NSEvent.ModifierFlags.option.rawValue)
        // AppKit gives these their titles, for the window that has the focus.
        let sidebar = view.addItem(withTitle: "Show Sidebar", action: #selector(NSSplitViewController.toggleSidebar(_:)), keyEquivalent: "")
        let inspector = view.addItem(withTitle: "Show Inspector", action: #selector(NSSplitViewController.toggleInspector(_:)), keyEquivalent: "")
        for item in [sidebar, inspector] {
            item.isHidden = true
            item.keyEquivalentModifierMask = [.control, .command]
        }
        add(to: view, title: "Enter Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)), key: "f", modifiers: NSEvent.ModifierFlags.command.rawValue | NSEvent.ModifierFlags.control.rawValue)

        let window = addMenu(to: bar, title: "Window")
        add(to: window, title: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), key: "m")
        add(to: window, title: "Zoom", action: #selector(NSWindow.performZoom(_:)))
        window.addItem(.separator())
        add(to: window, title: "Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)))

        let help = addMenu(to: bar, title: "Help")

        // Record the host-owned structure before AppKit inserts system items
        // and validates actions against whichever window has focus.
        let slots: [StandardSlot: Slot] = [
            .app: Slot(menu: application, anchor: application.items.first, afterAnchor: true),
            .file: Slot(menu: file, anchor: file.items.first),
            .edit: Slot(menu: edit, anchor: edit.items.last, afterAnchor: true),
            .view: Slot(menu: view, anchor: view.items.last),
            .window: Slot(menu: window, anchor: window.items[1], afterAnchor: true),
            .help: Slot(menu: help, anchor: nil),
        ]
        var labels: [ObjectIdentifier: MenuBarDump.Label] = [:]
        var standing: [NSMenuItem] = []
        func recordLabels(in menu: NSMenu) {
            for item in menu.items {
                if isStanding(item) { standing.append(item) }
                // Its key comes and goes.
                if ![find, sidebar, inspector].contains(item) { labels[ObjectIdentifier(item)] = MenuBarDump.Label(item) }
                if let submenu = item.submenu { recordLabels(in: submenu) }
            }
        }
        recordLabels(in: bar)
        standard = StandardBar(bar: bar, slots: slots, items: labels, standing: standing, development: development,
                               find: find, sidebar: sidebar, inspector: inspector)
        NSApp.mainMenu = bar
        NSApp.servicesMenu = services
        NSApp.windowsMenu = window
        NSApp.helpMenu = help
    }

    /// Edit > Find… is there while a window of the app has a search field in its
    /// toolbar, and is dimmed in the others. Without one it has no key, so the app
    /// can have Command-F. Whether that changed anything.
    static func showFind(_ shows: Bool) -> Bool { show(standard?.find, key: "f", shows) }

    /// The same for the items of the side panes.
    static func showPanes(sidebar: Bool, inspector: Bool) -> Bool {
        let changed = show(standard?.sidebar, key: "s", sidebar)
        return show(standard?.inspector, key: "i", inspector) || changed
    }

    private static func show(_ item: NSMenuItem?, key: String, _ shows: Bool) -> Bool {
        guard let item, item.isHidden == shows else { return false }
        item.isHidden = !shows
        item.keyEquivalent = shows ? key : ""
        return true
    }

    static let elementNames: Set<String> = ["ui-menu-bar", "ui-menu", "ui-menu-item", "ui-menu-separator"]

    /// AppKit's input character for an engine key. Shift lives in the flags.
    static func keyEquivalent(_ key: String, flags: UInt8) -> String? {
        if let letter = Keymap.asciiLetter(key) { return String(UnicodeScalar(letter)) }
        let equivalent: String
        if Keymap.namedKeys.values.contains(key) {
            equivalent = Keymap.specKey(key, flags: 0).characters
        } else {
            guard let scalar = key.unicodeScalars.first, key.unicodeScalars.count == 1,
                  scalar.properties.generalCategory != .control else { return nil }
            equivalent = key
        }
        if KeyModifiers(rawValue: flags).intersection(.withoutShift).isEmpty, equivalent == "\u{7F}" || equivalent == "\u{F728}" { return nil }
        return equivalent
    }

    static func keyFlags(_ modifiers: NSEvent.ModifierFlags) -> UInt8 {
        var flags: KeyModifiers = []
        if modifiers.contains(.control) { flags.insert(.control) }
        if modifiers.contains(.option) { flags.insert(.option) }
        if modifiers.contains(.shift) { flags.insert(.shift) }
        if modifiers.contains(.command) { flags.insert(.command) }
        return flags.rawValue
    }

    /// A chord as an app writes it, from a key's name or AppKit's character for it.
    static func chordName(_ key: String, flags: UInt8) -> String {
        let modifiers: [(KeyModifiers, String)] = [(.control, "ctrl"), (.option, "opt"), (.shift, "shift"), (.command, "cmd")]
        let active = KeyModifiers(rawValue: flags)
        let words = modifiers.compactMap { flag, name in active.contains(flag) ? name : nil }
        let name = Keymap.asciiLetter(key).map { String(UnicodeScalar($0)) } ?? Keymap.keyName(character: key) ?? key
        return (words + [name]).joined(separator: "+")
    }

    /// The standard commands that are there whatever has focus, and the step
    /// that does the same in a spec. An app cannot have their keys, while it
    /// can use Copy's when nothing is selected.
    private static let standing: [String: String?] = [
        NSStringFromSelector(#selector(NSApplication.hide(_:))): nil,
        NSStringFromSelector(#selector(NSApplication.hideOtherApplications(_:))): nil,
        NSStringFromSelector(#selector(NSApplication.terminate(_:))): "(quit)",
        NSStringFromSelector(#selector(NSWindow.performClose(_:))): "(close-window)",
        NSStringFromSelector(#selector(NSWindow.performMiniaturize(_:))): "(set-window-state minimized)",
        NSStringFromSelector(#selector(NSWindow.toggleFullScreen(_:))): "(set-window-state full-screen)",
    ]

    static func isStanding(_ item: NSMenuItem) -> Bool {
        item.action.map { standing[NSStringFromSelector($0)] != nil } ?? false
    }

    /// Whether AppKit's command acts on what has the focus or is selected: one
    /// of the Edit menu, of Services, or of a menu that AppKit opens for a text.
    /// Such a menu has services too, in a menu of its own, and those name a target.
    static func actsOnFocus(_ item: NSMenuItem, in press: Press? = nil) -> Bool {
        guard !(item is AppMenuItem) else { return false }
        var menu = item.menu
        while let above = menu, let parent = above.supermenu, parent !== standard?.bar { menu = parent }
        if let edit = standard?.slots[.edit]?.menu, menu === edit { return true }
        if menu?.supermenu == nil, press?.opensTextMenu ?? (item.target == nil) { return true }
        menu = item.menu
        while let above = menu, above !== NSApp.servicesMenu { menu = above.supermenu }
        return menu != nil
    }

    enum Leaving {
        /// What waits in the window ends first.
        case closes
        /// The window comes back as it is, so what waits there goes on waiting.
        case hides
    }

    /// Whether the key takes the person away from the window.
    static func leaving(_ event: NSEvent, from window: NSWindow) -> Leaving? {
        guard event.type == .keyDown, let standard else { return nil }
        for kind in [Leaving.closes, .hides] {
            let items = standard.standing.filter { leaving($0, from: window) == kind }
            if perform(event, by: items, using: AskedOnly()) { return kind }
        }
        return nil
    }

    private static func leaving(_ item: NSMenuItem, from window: NSWindow) -> Leaving? {
        switch item.action {
        case #selector(NSApplication.terminate(_:)): .closes
        case #selector(NSWindow.performClose(_:)): window.styleMask.contains(.closable) ? .closes : nil
        case #selector(NSApplication.hide(_:)), #selector(NSApplication.hideOtherApplications(_:)): .hides
        case #selector(NSWindow.performMiniaturize(_:)): window.styleMask.contains(.miniaturizable) ? .hides : nil
        default: nil
        }
    }

    /// Finds the item that has a key, and runs nothing.
    private struct AskedOnly: MenuCommands {
        func isAvailable(_ item: NSMenuItem) -> Bool { true }
        func perform(_ item: NSMenuItem) -> Bool { true }
    }

    static func specStep(for item: NSMenuItem) -> String? {
        item.action.flatMap { standing[NSStringFromSelector($0)] ?? nil }
    }

    /// AppKit's search for the target of a standard item, as if `window`
    /// were the key window. A popover or a panel leaves the rest to `main`.
    static func target(of item: NSMenuItem, in window: NSWindow?, main: NSWindow? = nil) -> NSObject? {
        guard let action = item.action else { return nil }
        if let target = item.target { return target as? NSObject }
        if let answers = EditAnswers.find(for: item, in: window, main: main) { return answers }
        for window in [window, main] {
            var responder: NSResponder? = window?.firstResponder ?? window
            while let next = responder {
                if next.responds(to: action) { return next }
                responder = next.nextResponder
            }
            for other in [window, window?.delegate as? NSObject] {
                if let other, other.responds(to: action) { return other }
            }
        }
        let others: [Any?] = [NSApp, NSApp?.delegate]
        return others.lazy.compactMap { $0 as? NSObject }.first { $0.responds(to: action) }
    }

    /// Whether AppKit would enable a standard item for that window if a person
    /// pressed its key there. A sheet cannot close, and a window of a fixed
    /// size has no full screen. The app is in front when it gets a key, so it
    /// can always hide and quit. AppKit's answer would be about this moment,
    /// when the app may be hidden or behind another.
    static func isAvailable(_ item: NSMenuItem, in window: NSWindow?, main: NSWindow? = nil) -> Bool {
        guard let target = target(of: item, in: window, main: main) else { return false }
        if target === NSApp, isStanding(item) { return true }
        let object = target as AnyObject
        return object.validateMenuItem?(item) ?? object.validateUserInterfaceItem?(item) ?? true
    }

    /// Gives Undo, Redo and Delete the titles that they have when the menu opens over that window.
    static func nameEditCommands(for window: NSWindow) {
        for item in standard?.slots[.edit]?.menu.items ?? [] where EditCommand(item.action) != nil { _ = isAvailable(item, in: window) }
    }

    /// The items of a menu bar that have a key, by that key and in the order
    /// in which AppKit looks for them.
    struct KeyedItems {
        private struct Named: Equatable {
            let item: ObjectIdentifier
            let title: String
        }

        private var items: [Keymap.MenuKey: [(place: Int, item: NSMenuItem)]] = [:]
        private var names: [Keymap.MenuKey: [Named]] = [:]

        init() {}

        @MainActor
        init(in bar: NSMenu) {
            var place = 0
            func add(_ menu: NSMenu) {
                for item in menu.items where !(item is DevelopmentMenuItem) {
                    if let submenu = item.submenu {
                        if !item.isHidden { add(submenu) }
                    } else if item.action != nil, hearsKeys(item), !needsGlobe(item), item.userKeyEquivalent.isEmpty {
                        let key = Keymap.MenuKey(item.keyEquivalent, flags: keyFlags(item.keyEquivalentModifierMask))
                        place += 1
                        items[key, default: []].append((place, item))
                        names[key, default: []].append(Named(item: ObjectIdentifier(item), title: item.title))
                    }
                }
            }
            add(bar)
        }

        /// The first item that takes the key of one of these chords in that window.
        @MainActor
        func shadowing(_ entries: [Keymap.Entry], window: NSWindow?) -> (NSMenuItem, Keymap.Entry)? {
            let found = entries.flatMap { entry in
                Keymap.menuKeys(of: entry).flatMap { items[$0] ?? [] }.map { (place: $0.place, item: $0.item, entry: entry) }
            }
            // Of two chords that type one key, the first is named.
            return found.enumerated().sorted { ($0.element.place, $0.offset) < ($1.element.place, $1.offset) }.lazy.map(\.element)
                .first { $0.item is AppMenuItem ? $0.item.isEnabled : isAvailable($0.item, in: window) }.map { ($0.item, $0.entry) }
        }

        /// The keys that other items have than in `earlier`, or that an item
        /// has under another title.
        func changedKeys(since earlier: KeyedItems) -> [Keymap.MenuKey] {
            names.filter { earlier.names[$0.key] != $0.value }.map(\.key) + earlier.names.keys.filter { names[$0] == nil }
        }

        /// Only what `changedKeys` compares, which keeps no item of the app.
        mutating func letGo() { items = [:] }
    }

    /// Whether AppKit runs the item by a key. On a Mac with a Globe key, it moves
    /// Enter Full Screen to Globe-F, and leaves Control-Command-F to a hidden item.
    private static func hearsKeys(_ item: NSMenuItem) -> Bool {
        !item.keyEquivalent.isEmpty && (!item.isHidden || item.allowsKeyEquivalentWhenHidden)
    }

    /// Whether the key is held with Globe (fn), which only a system command can ask for.
    private static func needsGlobe(_ item: NSMenuItem) -> Bool { item.keyEquivalentModifierMask.contains(.function) }

    /// An arrow, F1, Home and the like, in the range that AppKit keeps for them.
    private static func hasFunctionKey(_ item: NSMenuItem) -> Bool {
        item.keyEquivalent.unicodeScalars.contains { (0xF700...0xF8FF).contains($0.value) }
    }

    /// AppKit can claim a disabled equivalent and can dispatch hidden
    /// items. Match only eligible entries by the equivalents AppKit kept,
    /// preserving the original sender. `chosen` gets the item before it runs.
    static func performKeyEquivalent(_ event: NSEvent, in menu: NSMenu, using commands: any MenuCommands,
                                     chosen: @escaping (NSMenuItem) -> Void = { _ in }) -> Bool {
        var eligible: [NSMenuItem] = []
        func collect(_ menu: NSMenu) {
            menu.update()
            for item in menu.items {
                if let submenu = item.submenu {
                    if !item.isHidden { collect(submenu) }
                    continue
                }
                guard item.action != nil, hearsKeys(item), !(item is DevelopmentMenuItem) else { continue }
                if let appItem = item as? AppMenuItem, let mirror = appItem.mirror {
                    guard mirror.validateMenuItem(appItem) else { continue }
                } else {
                    guard commands.isAvailable(item) else { continue }
                }
                eligible.append(item)
            }
        }
        collect(menu)
        return perform(event, by: eligible, using: commands, chosen: chosen)
    }

    /// Reload gives way to every command of the app, so it is asked last and
    /// alone.
    static func performDevelopmentKey(_ event: NSEvent, using commands: any MenuCommands) -> Bool {
        guard let item = standard?.development, !item.keyEquivalent.isEmpty, commands.isAvailable(item) else { return false }
        return perform(event, by: [item], using: commands)
    }

    private static func perform(_ event: NSEvent, by eligible: [NSMenuItem], using commands: any MenuCommands,
                                chosen: @escaping (NSMenuItem) -> Void = { _ in }) -> Bool {
        let actions = MenuKeyActions(commands, chosen: chosen)
        let copies = eligible.filter { !needsGlobe($0) }.map { item in
            // AppKit finds a letter with Shift by its capital in every key event,
            // and by the small letter only in one that a keyboard made.
            var key = item.keyEquivalent
            if item.keyEquivalentModifierMask.contains(.shift), let letter = Keymap.asciiLetter(key) {
                key = String(UnicodeScalar(letter - 32))
            }
            let equivalent = NSMenuItem(title: item.title, action: nil, keyEquivalent: key)
            equivalent.keyEquivalentModifierMask = item.keyEquivalentModifierMask
            return (item, equivalent)
        }
        if actions.perform(event, by: copies) { return true }

        // AppKit's copy of its own item keeps Globe, and hears no key without it.
        // The event of an arrow or a function key always says that Globe is held.
        // AppKit sees through that in the event it got, but not in one that was made
        // for another window, so there such a key belongs to the app.
        guard event.modifierFlags.contains(.function) else { return false }
        let isOriginal = event === NSApp?.currentEvent
        let own = eligible.filter { needsGlobe($0) && (isOriginal || !hasFunctionKey($0)) }
        return actions.perform(event, by: own.compactMap { item in (item.copy() as? NSMenuItem).map { (item, $0) } })
    }

    /// The positions of the longest run of `places` that rises, so that
    /// everything else moves around it. A nil place is never in the run.
    static func longestRise(_ places: [Int?]) -> [Int] {
        // `ends[n]` ends the best run of n + 1 places found so far.
        var ends: [(index: Int, place: Int)] = [], before = [Int?](repeating: nil, count: places.count)
        for (index, place) in places.enumerated() {
            guard let place else { continue }
            var low = 0, high = ends.count
            while low < high {
                let middle = (low + high) / 2
                if ends[middle].place < place { low = middle + 1 } else { high = middle }
            }
            before[index] = low > 0 ? ends[low - 1].index : nil
            if low < ends.count { ends[low] = (index, place) } else { ends.append((index, place)) }
        }
        var run: [Int] = [], next = ends.last?.index
        while let index = next {
            run.append(index)
            next = before[index]
        }
        return run.reversed()
    }

    private static func addMenu(to parent: NSMenu, title: String) -> NSMenu {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let menu = NSMenu(title: title)
        item.submenu = menu
        parent.addItem(item)
        return menu
    }

    private static func add(to menu: NSMenu, title: String, action: Selector, key: String = "",
                            modifiers: UInt = NSEvent.ModifierFlags.command.rawValue) {
        let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = NSEvent.ModifierFlags(rawValue: modifiers)
    }
}

/// The responder selectors AppKit uses for Undo and Redo menu items.
@objc private protocol MenuUndoActions {
    func undo(_ sender: Any?)
    func redo(_ sender: Any?)
}

/// Where a standard menu item's command goes. An app's own items do not
/// pass through here.
@MainActor
protocol MenuCommands {
    /// Whether the command has a target that accepts it now.
    func isAvailable(_ item: NSMenuItem) -> Bool
    func perform(_ item: NSMenuItem) -> Bool
}

/// AppKit's own validation and dispatch, from the key window.
struct AppKitMenuCommands: MenuCommands {
    func isAvailable(_ item: NSMenuItem) -> Bool { item.isEnabled }

    func perform(_ item: NSMenuItem) -> Bool {
        guard let action = item.action else { return false }
        return NSApp.sendAction(action, to: item.target, from: item)
    }
}

/// The same from another window. A key that waited can be for one that is not in
/// front any more, and AppKit would look for its target in the one that is.
struct WindowMenuCommands: MenuCommands {
    let window: NSWindow
    let main: NSWindow

    func isAvailable(_ item: NSMenuItem) -> Bool {
        item is AppMenuItem ? item.isEnabled : Menus.isAvailable(item, in: window, main: main)
    }

    func perform(_ item: NSMenuItem) -> Bool {
        guard let action = item.action, let target = Menus.target(of: item, in: window, main: main) else { return false }
        return NSApp.sendAction(action, to: target, from: item)
    }
}

/// A command of a development session. Its key gives way to the app's own
/// commands and shortcuts, because the shipped app does not have it.
@MainActor
final class DevelopmentMenuItem: NSMenuItem {
    private var key: (String, NSEvent.ModifierFlags)?

    /// AppKit clears the key of an item that joins the menu bar when another
    /// item has it, so this one lets go of it first.
    func giveWay(to declared: AppMenuItem.DeclaredEquivalent) {
        guard declared.isKept(by: self) else { return }
        key = (keyEquivalent, keyEquivalentModifierMask)
        keyEquivalent = ""
    }

    func takeBack(unless isTaken: (NSMenuItem) -> Bool) {
        guard let (own, modifiers) = key else { return }
        let detached = NSMenuItem(title: "", action: nil, keyEquivalent: own)
        detached.keyEquivalentModifierMask = modifiers
        guard !isTaken(detached) else { return }
        (keyEquivalent, keyEquivalentModifierMask) = (own, modifiers)
        key = nil
    }
}

/// The main menu must yield the event after the host's ordered dispatch.
@MainActor
final class HostMenuBar: NSMenu {
    // AppKit imports this override as nonisolated. The runtime check
    // below keeps access to the event on the main actor.
    nonisolated(unsafe) private weak var routedEvent: NSEvent?

    func skipAppKitEquivalent(for event: NSEvent) {
        routedEvent = event
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        MainActor.preconditionIsolated()
        guard routedEvent !== event else { return false }
        return super.performKeyEquivalent(with: event)
    }
}

/// A command that the app declares. Standard and system-inserted items use NSMenuItem.
@MainActor
final class AppMenuItem: NSMenuItem {
    struct DeclaredEquivalent {
        /// The key and modifiers as AppKit gives them back for an item in no
        /// menu, so a difference in the menu bar is a change that AppKit made.
        let key: String
        let modifiers: NSEvent.ModifierFlags
        let name: String

        func isKept(by item: NSMenuItem) -> Bool {
            item.keyEquivalent == key && item.keyEquivalentModifierMask == modifiers
        }
    }

    weak var node: Node?
    weak var mirror: Menus.Mirror?
    var declaredEquivalent: DeclaredEquivalent?
}

/// The menu of an element or a button. It has no item of the app until it opens.
@MainActor
final class LocalMenu: NSMenu {
    /// The `ui-menu` whose items it shows now. Without one it doesn't open.
    var declaration: () -> Node? = { nil }
    /// What the click, key or VoiceOver asked for, where one menu serves many rows.
    weak var asked: Node?
    /// What VoiceOver reads for a group that has the menu, asked when it reads it.
    var contents: (() -> String?)?
    /// Shows the title of a pull-down button and stays in front.
    var heading: NSMenuItem?
    weak var button: NSPopUpButton?

    /// A pull-down button loses its title with the item that was chosen last.
    func showHeading() { button?.synchronizeTitleAndSelectedItem() }
}

@MainActor
private final class MenuKeyActions: NSObject {
    private(set) var handled = false
    private let commands: any MenuCommands

    private let chosen: (NSMenuItem) -> Void

    init(_ commands: any MenuCommands, chosen: @escaping (NSMenuItem) -> Void) {
        self.commands = commands
        self.chosen = chosen
    }

    /// Runs the item whose copy AppKit finds by the key.
    func perform(_ event: NSEvent, by copies: [(item: NSMenuItem, copy: NSMenuItem)]) -> Bool {
        guard !copies.isEmpty else { return false }
        let menu = NSMenu()
        menu.autoenablesItems = false
        for (item, copy) in copies {
            (copy.isHidden, copy.isEnabled) = (false, true)
            (copy.target, copy.action, copy.representedObject) = (self, #selector(run(_:)), item)
            menu.addItem(copy)
        }
        return menu.performKeyEquivalent(with: event) && handled
    }

    @objc func run(_ sender: NSMenuItem) {
        guard let item = sender.representedObject as? NSMenuItem else { return }
        chosen(item)
        if let item = item as? AppMenuItem, let mirror = item.mirror {
            handled = mirror.choose(item)
        } else {
            handled = commands.perform(item)
        }
    }
}

extension Menus {
    /// Retains each native item across attribute changes and reorders.
    @MainActor
    final class Mirror: NSObject, NSMenuItemValidation, NSMenuDelegate {
        private let standard: StandardBar?
        private let blocked: (Node) -> Bool
        private let toolbarMenuAvailable: (Node) -> Bool
        /// Whether the item is ticked, with what waits for its turn.
        private let checked: (Node) -> String?
        /// Whether the element or button that has the menu can be used.
        private let localMenuAvailable: (Node) -> Bool
        let dispatch: (Node, String) -> Bool
        /// The node got its item because the menu that has it opens.
        private let built: (Node) -> Void
        /// A choice that was on offer, and came to nothing.
        private let refused: (Node?) -> Void
        /// The menus that have their items: the one that is open, or was last, and the
        /// one that AppKit asked about since. AppKit sends the choice after it has closed
        /// the menu, so its items stay until another one opens. From one status item to
        /// the next, it can ask for the second menu before it has closed the first.
        private var filled: [(root: Node, menu: LocalMenu)] = []
        /// Shows a menu on the screen, and returns once it has closed. No menu shows
        /// where no alert does.
        var shows: ((NSMenu, NSEvent, NSView) -> Void)? = Settings.current.alerts ? { NSMenu.popUpContextMenu($0, with: $1, for: $2) } : nil
        /// The menu of an element, row or button that is open.
        private(set) weak var openLocal: LocalMenu?
        /// Whether the last choice reached the app.
        private var wasHeard = false
        private var bars: [Node] = []
        var activeBar: Node? { bars.last }
        private var items: [ObjectIdentifier: NSMenuItem] = [:]
        private var owned: Set<ObjectIdentifier> = []
        private var marked: [ObjectIdentifier: Node] = [:]
        private var barChanged = false
        private var keysChanged = false
        /// The app's items in each standing menu, in menu order.
        private var projected: [ObjectIdentifier: (slot: Slot, items: [NSMenuItem])] = [:]
        private var insertions: Int64 = 0
        private(set) var tracking: Set<ObjectIdentifier> = []
        private var retired = false
        /// The items that have a key and whose problem was not reported.
        private var keyed: [ObjectIdentifier: AppMenuItem] = [:]

        init(standard: StandardBar?, blocked: @escaping (Node) -> Bool,
             toolbarMenuAvailable: @escaping (Node) -> Bool = { _ in false },
             localMenuAvailable: @escaping (Node) -> Bool = { _ in true },
             checked: @escaping (Node) -> String? = { $0.attrs["checked"] },
             refused: @escaping (Node?) -> Void = { _ in },
             built: @escaping (Node) -> Void = { _ in },
             dispatch: @escaping (Node, String) -> Bool) {
            self.standard = standard
            self.blocked = blocked
            self.toolbarMenuAvailable = toolbarMenuAvailable
            self.localMenuAvailable = localMenuAvailable
            self.checked = checked
            self.refused = refused
            self.built = built
            self.dispatch = dispatch
            super.init()
        }

        static func validatePlacement(_ node: Node) {
            // A conditional can leave an empty text node or a comment
            // as its insertion point. Neither has a native menu item.
            if case .comment = node.kind { return }
            if case .text = node.kind, node.text.isEmpty { return }
            guard let parent = node.parent else { return }
            let name = node.name ?? "text"
            let context = parent.name ?? "text"
            let isMenu = context == "ui-menu"
            let isBar = context == "ui-menu-bar"
            let valid: Bool
            switch name {
            case "ui-menu-bar": valid = !elementNames.contains(context)
            case "ui-menu": valid = isMenu || isBar || context == "ui-toolbar-menu" || localOwners.contains(context)
            case "ui-menu-item", "ui-menu-separator": valid = isMenu
            default: valid = !elementNames.contains(context)
            }
            if !valid { fatal("\(name) cannot be mounted inside \(context)") }
        }

        func item(_ node: Node) -> NSMenuItem? { items[ObjectIdentifier(node)] }

        // AppKit copies the submenu for the toolbar's overflow menu. Its
        // represented object tracks the original sender without retaining it.
        @MainActor
        private final class ToolbarSource {
            weak var item: AppMenuItem?
            init(_ item: AppMenuItem) { self.item = item }
        }

        static let localOwners: Set<String> = ["ui-context-menu", "ui-menu-button", "ui-list", "ui-status-item"]

        /// The outermost `ui-menu` around the node, or the node itself. Its parent
        /// is the bar, or what has the menu.
        private static func root(of node: Node) -> Node {
            var root = node
            while let parent = root.parent, parent.name == "ui-menu" { root = parent }
            return root
        }

        private static func owner(of node: Node) -> String? { root(of: node).parent?.name }

        /// Whether the node is part of a menu that is made when it opens.
        static func isLocal(_ node: Node) -> Bool {
            elementNames.contains(node.name ?? "") && owner(of: node).map(localOwners.contains) == true
        }

        func mount(_ node: Node) {
            Self.validatePlacement(node)
            guard let name = node.name, elementNames.contains(name), !retired else { return }
            if name == "ui-menu-bar" {
                bars.append(node)
                barChanged = true
                return
            }
            if Self.isLocal(node) {
                let root = Self.root(of: node)
                if root === node || !isFilled(root) { return }
            }

            let native: NSMenuItem
            switch name {
            case "ui-menu":
                let owner = AppMenuItem(title: "", action: nil, keyEquivalent: "")
                let menu = NSMenu()
                menu.delegate = self
                owner.submenu = menu
                native = owner
            case "ui-menu-item":
                let action = AppMenuItem(title: "", action: #selector(runItem(_:)), keyEquivalent: "")
                action.node = node
                action.mirror = self
                if Self.owner(of: node) == "ui-toolbar-menu" { action.representedObject = ToolbarSource(action) }
                action.target = self
                native = action
            default: native = .separator()
            }
            items[ObjectIdentifier(node)] = native
            owned.insert(ObjectIdentifier(native))
            for name in node.attrs.keys { attribute(node, name) }
            mark(node.parent)
            mark(node)
        }

        func mark(_ parent: Node?) {
            guard let parent else { return }
            if parent.name == "ui-menu", item(parent) != nil || isFilled(parent) {
                marked[ObjectIdentifier(parent)] = parent
            } else if parent === activeBar {
                barChanged = true
            }
        }

        private func removeItemState(for node: Node) {
            let key = ObjectIdentifier(node)
            marked.removeValue(forKey: key)
            if let item = items.removeValue(forKey: key) {
                let itemKey = ObjectIdentifier(item)
                owned.remove(itemKey)
                keyed.removeValue(forKey: itemKey)
            }
        }

        func forget(_ node: Node) {
            closeLocal(node)
            mark(node.parent)
            if node.name == "ui-menu-bar" {
                if node === activeBar { barChanged = true }
                bars.removeAll { $0 === node }
            }
            removeItemState(for: node)
        }

        func attribute(_ node: Node, _ name: String) {
            guard let item = item(node) else { return }
            switch name {
            case "slot": mark(node)
            case "title":
                item.title = node.attrs[name] ?? ""
                item.submenu?.title = item.title
            case "enabled": item.isEnabled = node.attrs[name] != "false"
            case "checked": item.state = checked(node) == "true" ? .on : .off
            case "icon":
                let word = node.attrs[name] ?? "none"
                if word.hasPrefix("symbol:") {
                    item.image = NSImage(systemSymbolName: String(word.dropFirst(7)), accessibilityDescription: nil)
                } else if word == "none" {
                    item.image = nil
                } else {
                    fatal("ui-menu-item: unknown icon \(word)")
                }
            case "keymap-down":
                guard let action = item as? AppMenuItem else { return }
                guard Self.owner(of: node) == "ui-menu-bar" else { return }
                keysChanged = true
                guard let word = node.attrs[name] else {
                    keyed.removeValue(forKey: ObjectIdentifier(item))
                    item.keyEquivalent = ""
                    action.declaredEquivalent = nil
                    return
                }
                let map = Keymap(word)
                guard map.entries.count == 1, map.every == nil, let chord = map.entries.first else {
                    fatal("ui-menu-item: a menu key equivalent must have one chord")
                }
                let flags = chord.commandModifiers
                guard let key = Menus.keyEquivalent(chord.key, flags: flags) else {
                    fatal("ui-menu-item: invalid menu key \(Host.quote(chord.key)) (use Ui.command_key(\"Backspace\") or Ui.command_key(\"Delete\") for a deletion shortcut)")
                }
                let flagSet = KeyModifiers(rawValue: flags)
                var modifiers: NSEvent.ModifierFlags = []
                if flagSet.contains(.control) { modifiers.insert(.control) }
                if flagSet.contains(.option) { modifiers.insert(.option) }
                if flagSet.contains(.shift) { modifiers.insert(.shift) }
                if flagSet.contains(.command) { modifiers.insert(.command) }
                // AppKit can clear the key of an item in the menu bar at once,
                // so ask what it makes of this one outside it.
                let detached = NSMenuItem(title: "", action: nil, keyEquivalent: key)
                detached.keyEquivalentModifierMask = modifiers
                let declared = AppMenuItem.DeclaredEquivalent(
                    key: detached.keyEquivalent, modifiers: detached.keyEquivalentModifierMask,
                    name: Menus.chordName(chord.key, flags: flags)
                )
                standard?.development?.giveWay(to: declared)
                item.keyEquivalent = key
                item.keyEquivalentModifierMask = modifiers
                action.declaredEquivalent = declared
                keyed[ObjectIdentifier(item)] = action
            default: break
            }
        }

        /// Whether an item came, went, moved or changed its key.
        @discardableResult
        func rebuildMarked() -> Bool {
            let changed = marked.values
            guard !changed.isEmpty || barChanged || keysChanged else { return false }
            keysChanged = false
            marked.removeAll()
            for node in changed {
                if let slot = node.attrs["slot"] {
                    guard node.parent?.name == "ui-menu-bar",
                          StandardSlot(rawValue: slot) != nil else {
                        fatal("ui-menu: invalid standard slot \(Host.quote(slot)) in \(node.parent?.name ?? "none")")
                    }
                    if node.parent === activeBar { barChanged = true }
                    continue
                }
                if let menu = filled.first(where: { $0.root === node })?.menu {
                    let heading = menu.heading
                    arrange(node.children.compactMap(item), in: Slot(menu: menu, anchor: heading, afterAnchor: true),
                            replacing: menu.items.filter { $0 !== heading })
                    menu.showHeading()
                    continue
                }
                guard let menu = item(node)?.submenu else { continue }
                arrange(node.children.compactMap(item), in: Slot(menu: menu, anchor: nil), replacing: menu.items)
            }
            if barChanged {
                barChanged = false
                projectActiveBar()
            }
            standard?.development?.takeBack { key in
                items.values.contains { ($0 as? AppMenuItem)?.declaredEquivalent?.isKept(by: key) == true && place(of: $0) != nil }
            }
            return true
        }

        /// The app's items whose declared key never runs them:
        /// AppKit changed it, or a standing command before it has the same
        /// key. A key that the person chose in System Settings is theirs.
        func lostKeys(isAvailable: (NSMenuItem, Node) -> Bool) -> [String] {
            guard let standard, activeBar != nil, !keyed.isEmpty else { return [] }
            let standing = standard.standing.filter { !$0.keyEquivalent.isEmpty && $0.userKeyEquivalent.isEmpty }
            var lost: [(place: [Int], problem: String)] = []
            for item in keyed.values {
                guard let declared = item.declaredEquivalent, let node = item.node, item.userKeyEquivalent.isEmpty else { continue }
                let rivals = standing.filter { declared.isKept(by: $0) }
                let kept = declared.isKept(by: item)
                guard !kept || !rivals.isEmpty, let place = place(of: item) else { continue }
                let name = Host.quote(item.title), key = Host.quote(declared.name)
                let problem: String
                if let winner = rivals.first(where: { rival in
                    isAvailable(rival, node) && self.place(of: rival).map { $0.lexicographicallyPrecedes(place) } == true
                }) {
                    problem = "the key \(key) of the menu item \(name) runs the standard item \(Host.quote(winner.title))"
                } else if kept || isChosen(declared, in: standard.bar) {
                    continue
                } else if item.keyEquivalent.isEmpty {
                    problem = "macOS removed the key \(key) from the menu item \(name)"
                } else {
                    let now = Menus.chordName(item.keyEquivalent, flags: Menus.keyFlags(item.keyEquivalentModifierMask))
                    problem = "macOS changed the key \(key) of the menu item \(name) to \(Host.quote(now))"
                }
                lost.append((place, "\(problem), so choose another key"))
            }
            return lost.sorted { $0.place.lexicographicallyPrecedes($1.place) }.map(\.problem)
        }

        /// Whether the person gave this key to another item, which took it
        /// from the app's.
        private func isChosen(_ key: AppMenuItem.DeclaredEquivalent, in menu: NSMenu) -> Bool {
            menu.items.contains { item in
                (!item.userKeyEquivalent.isEmpty && key.isKept(by: item)) || item.submenu.map { isChosen(key, in: $0) } == true
            }
        }

        /// The indexes that lead to an item from the menu bar, or nil when it
        /// is in no menu of the bar.
        private func place(of item: NSMenuItem) -> [Int]? {
            var path: [Int] = []
            var cursor: NSMenuItem? = item
            while let current = cursor, let menu = current.menu {
                path.append(menu.index(of: current))
                if menu === standard?.bar { return path.reversed() }
                cursor = menu.supermenu.flatMap { parent in parent.items.first { $0.submenu === menu } }
            }
            return nil
        }

        private func projectActiveBar() {
            var wanted: [ObjectIdentifier: (slot: Slot, items: [NSMenuItem])] = [:]
            func add(_ items: [NSMenuItem], to slot: Slot) {
                wanted[ObjectIdentifier(slot.menu), default: (slot, [])].items += items
            }
            if let standard, let activeBar {
                let window = standard.slots[.window]?.menu
                let anchor = standard.bar.items.first { $0.submenu === window }
                for node in activeBar.children {
                    if let name = node.attrs["slot"], let slot = StandardSlot(rawValue: name).flatMap({ standard.slots[$0] }) {
                        add(node.children.compactMap(item), to: slot)
                    } else if let item = item(node) {
                        add([item], to: Slot(menu: standard.bar, anchor: anchor))
                    }
                }
            }
            // An item can go to another menu, so every menu lets go first.
            for (menu, held) in projected {
                let staying = Set((wanted[menu]?.items ?? []).map(ObjectIdentifier.init))
                for item in held.items where !staying.contains(ObjectIdentifier(item)) { held.slot.menu.removeItem(item) }
                projected[menu]?.items.removeAll { !staying.contains(ObjectIdentifier($0)) }
            }
            for (menu, next) in wanted { arrange(next.items, in: next.slot, replacing: projected[menu]?.items ?? []) }
            projected = wanted
        }

        private static func positions(_ items: [NSMenuItem]) -> [ObjectIdentifier: Int] {
            var places: [ObjectIdentifier: Int] = [:]
            for (place, item) in items.enumerated() { places[ObjectIdentifier(item)] = place }
            return places
        }

        /// Put `items` at the slot's anchor in place of `held`, which are
        /// there now. Only the items that are new or moved go in.
        private func arrange(_ items: [NSMenuItem], in slot: Slot, replacing held: [NSMenuItem]) {
            let places = Self.positions(held)
            let kept = Menus.longestRise(items.map { places[ObjectIdentifier($0)] })
            let staying = Set(kept.map { ObjectIdentifier(items[$0]) })
            for item in held where !staying.contains(ObjectIdentifier(item)) { slot.menu.removeItem(item) }
            // AppKit adds items of its own to a standing menu, so go by the
            // items that stay and not by a distance from the anchor.
            let now = Self.positions(slot.menu.items)
            let anchor = slot.anchor.flatMap { now[ObjectIdentifier($0)] }.map { slot.afterAnchor ? $0 + 1 : $0 }
            var next = kept.first.flatMap { now[ObjectIdentifier(items[$0])] } ?? anchor ?? slot.menu.numberOfItems
            var added = 0
            for item in items {
                if staying.contains(ObjectIdentifier(item)), let place = now[ObjectIdentifier(item)] {
                    next = place + added + 1
                } else {
                    slot.menu.insertItem(item, at: next)
                    next += 1
                    added += 1
                }
            }
            insertions += Int64(added)
        }

        /// The items put into menus since the last call.
        func takeInsertions() -> Int64 {
            defer { insertions = 0 }
            return insertions
        }

        /// Show a menu that AppKit doesn't open by itself.
        func popUp(_ menu: NSMenu, with event: NSEvent, for view: NSView) {
            if let shows { return shows(menu, event, view) }
            menuNeedsUpdate(menu)
            menuWillOpen(menu)
        }

        /// AppKit asks before it shows a menu, and at other times too.
        func menuNeedsUpdate(_ menu: NSMenu) {
            // An open menu stays what it was opened for, whatever is there now.
            guard let menu = menu as? LocalMenu, !retired, openLocal !== menu else { return }
            guard let root = menu.declaration() else { return letGo { $0.menu === menu } }
            // What the page changes since goes into these items as it comes.
            if filled.contains(where: { $0.menu === menu && $0.root === root }) { return }
            letGo { $0.menu !== openLocal }
            // An item is in one menu at a time.
            if isFilled(root) { return }
            filled.append((root, menu))
            root.walk { node in
                guard node !== root else { return }
                mount(node)
                built(node)
            }
            mark(root)
            rebuildMarked()
        }

        /// Whether the menu of this `ui-menu` has its items.
        func isFilled(_ root: Node) -> Bool { filled.contains { $0.root === root } }

        /// What the menu of this `ui-menu` was for leaves the page.
        func closeLocal(_ root: Node) {
            guard let menu = filled.first(where: { $0.root === root })?.menu else { return }
            menu.cancelTracking()
            menuDidClose(menu)
            letGo { $0.root === root }
        }

        private func letGo(where goes: ((root: Node, menu: LocalMenu)) -> Bool) {
            for (root, menu) in filled where goes((root, menu)) {
                root.walk(removeItemState)
                for item in menu.items where item !== menu.heading { menu.removeItem(item) }
                menu.showHeading()
            }
            filled.removeAll(where: goes)
        }

        func retire() {
            for (root, _) in filled { closeLocal(root) }
            retired = true
            bars.removeAll()
            projectActiveBar()
            items.removeAll()
            owned.removeAll()
            marked.removeAll()
            tracking.removeAll()
            keyed.removeAll()
        }

        func menuWillOpen(_ menu: NSMenu) {
            if let menu = menu as? LocalMenu { openLocal = menu } else { tracking.insert(ObjectIdentifier(menu)) }
        }

        func menuDidClose(_ menu: NSMenu) {
            if menu === openLocal { openLocal = nil }
            tracking.remove(ObjectIdentifier(menu))
        }

        private func availableCommand(_ item: NSMenuItem) -> Node? {
            let original = (item.representedObject as? ToolbarSource)?.item ?? (item as? AppMenuItem)
            guard !retired, let original, let node = original.node,
                  self.item(node) === original, node.attrs["enabled"] != "false" else { return nil }
            var parent = node.parent
            while let ancestor = parent {
                if ancestor === activeBar { return original === item && !blocked(node) ? node : nil }
                if ancestor.name == "ui-toolbar-menu" { return toolbarMenuAvailable(ancestor) ? node : nil }
                // It belongs to the app and not to a window, as the menu bar does.
                if ancestor.name == "ui-status-item" { return blocked(node) ? nil : node }
                if let name = ancestor.name, Self.localOwners.contains(name) { return localMenuAvailable(ancestor) ? node : nil }
                parent = ancestor.parent
            }
            return nil
        }

        func validateMenuItem(_ item: NSMenuItem) -> Bool { availableCommand(item) != nil }

        @objc private func runItem(_ sender: NSMenuItem) {
            wasHeard = choose(sender)
            if !wasHeard { refused((sender as? AppMenuItem)?.node) }
        }

        func choose(_ sender: NSMenuItem) -> Bool {
            guard let node = availableCommand(sender) else { return false }
            return dispatch(node, node.attrs["checked"] == nil ? "select" : "change")
        }

        func choose(path: [String]) -> String? {
            guard path.count >= 2, let bar = standard?.bar else { return "menu needs a menu title and an item title" }
            return choose(path: path, in: bar)
        }

        func choose(path: [String], in root: NSMenu) -> String? {
            var menu = root
            for (index, title) in path.enumerated() {
                let found = menu.items.filter { !$0.isSeparatorItem && !$0.isHidden && $0.title == title }
                guard let item = found.first, found.count == 1 else {
                    return "found \(found.count) entries named \(Host.quote(title)) in the menu path"
                }
                if index == path.count - 1 {
                    guard let action = item as? AppMenuItem, action.mirror === self else {
                        return "menu item \(Host.quote(title)) is a system command"
                    }
                    guard item.submenu == nil else { return "menu item \(Host.quote(title)) is a submenu" }
                    guard availableCommand(item) != nil else { return "menu item \(Host.quote(title)) is unavailable" }
                    menu.update()
                    menuDidClose(root)
                    wasHeard = false
                    menu.performActionForItem(at: menu.index(of: item))
                    return wasHeard ? nil : "the choice of menu item \(Host.quote(title)) did not reach the app"
                }
                guard let submenu = item.submenu else { return "menu item \(Host.quote(title)) has no submenu" }
                menu = submenu
            }
            return nil
        }

        func dump() -> [String] {
            guard let standard else { return [] }
            return MenuBarDump.lines(standard.bar, originals: standard.items) { item in
                if standard.isOptional(item) { return !item.isHidden }
                let id = ObjectIdentifier(item)
                return standard.items[id] != nil || owned.contains(id)
            }
        }
    }
}
