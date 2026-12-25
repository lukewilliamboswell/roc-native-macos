import AppKit
import HostCore
import HostObserve

/// How a viewless element responds to a change in its children or text.
enum RefreshOwner {
    case ancestor
    case selfAndAncestor
    case selfOnly
}

/// One object per kind and host. Nodes cache the object, including nodes
/// whose native views are deferred until a row becomes visible.
@MainActor
protocol ElementKind: AnyObject {
    static var names: [String] { get }
    func make(_ n: Node) -> NSView?
    func set(_ n: Node, _ name: String, _ value: String?) -> Bool
    func refresh(_ n: Node)
    func detach(_ n: Node)
    func isPaintOnly(_ attr: String) -> Bool

    /// A declaration can outlive a native view as tiles are recycled.
    func mount(_ n: Node)
    func unmount(_ n: Node, in window: WindowHost)
    func attach(_ n: Node)
    func shownNode(_ n: Node) -> Node?
    func refreshOwner(_ n: Node) -> RefreshOwner
    /// Give a new view's item its rule, or what a leaf needs beyond AppKit's
    /// own answer.
    func layout(_ n: Node, _ item: LayoutItem)

    /// Whether its view shows text in the font around it (FontKind.swift).
    func takesFont(_ n: Node) -> Bool
    func applyFont(_ n: Node)

    var ownsSeparateWindow: Bool { get }
    var refreshesWithoutViewOnRealize: Bool { get }
    func recycle(_ n: Node, in window: WindowHost)

    /// Consume a mutation to the model before applying native attributes.
    /// Realizing a held row must not replay these mutations.
    func write(_ n: Node, _ name: String, _ value: String?, record: Bool) -> Bool
}

extension ElementKind {
    func make(_ n: Node) -> NSView? { nil }
    func set(_ n: Node, _ name: String, _ value: String?) -> Bool { false }
    func isPaintOnly(_ attr: String) -> Bool { false }
    func detach(_ n: Node) {}
    func attach(_ n: Node) {}
    func mount(_ n: Node) {}
    func unmount(_ n: Node, in window: WindowHost) {}
    func refresh(_ n: Node) {}
    func shownNode(_ n: Node) -> Node? { n }
    func refreshOwner(_ n: Node) -> RefreshOwner { .ancestor }
    func layout(_ n: Node, _ item: LayoutItem) {}
    func takesFont(_ n: Node) -> Bool { false }
    /// The font of a control goes with its size.
    func applyFont(_ n: Node) { _ = set(n, "size", n.attrs["size"]) }
    var ownsSeparateWindow: Bool { false }
    var refreshesWithoutViewOnRealize: Bool { false }
    func recycle(_ n: Node, in window: WindowHost) {}
    func write(_ n: Node, _ name: String, _ value: String?, record: Bool) -> Bool { false }
}

/// A target or delegate can remain in an AppKit autorelease pool after
/// reload. It may send events only while its host and node are live.
@MainActor
class ElementHandler: NSObject {
    weak var host: Host?

    init(_ host: Host) {
        self.host = host
        super.init()
    }
}

@MainActor
final class ElementRegistry {
    private(set) var kinds: [String: any ElementKind] = [:]

    func install(on host: Host) {
        register(AlertKind(host))
        register(AnnouncementKind(host))
        register(AssetImageKind(host))
        register(BoxKind(host))
        register(ButtonKind(host))
        register(CheckboxKind(host))
        register(ColorWellKind(host))
        register(ContextMenuKind(host))
        register(DisclosureKind(host))
        register(DockTileKind(host))
        register(DragSourceKind(host))
        register(DrawingSurfaceKind(host))
        register(DropdownKind(host))
        register(EditableTextKind(host))
        register(EditCommandKind(host))
        register(FileElementsKind(host))
        register(FileImageKind(host))
        register(FlowKind(host))
        register(FontKind(host))
        register(FormGridKind(host))
        register(FormRowKind(host))
        register(GroupBoxKind(host))
        register(HoverKind(host))
        register(LabeledKind(host))
        register(LayoutSpacerKind(host))
        register(LevelKind(host))
        register(LinkKind(host))
        register(ListKind(host))
        register(MenuButtonKind(host))
        register(MenuKind(host))
        register(OutlineKind(host))
        register(OverlayKind(host))
        register(PickerKind(host))
        register(PopoverAnchorKind(host))
        register(PanesKind(host))
        register(PopoverKind(host))
        register(ProgressKind(host))
        register(RadioGroupKind(host))
        register(ScrollKind(host))
        register(SegmentedKind(host))
        register(SheetKind(host))
        register(ShortcutKind(host))
        register(SliderKind(host))
        register(SplitKind(host))
        register(StackKind(host))
        register(StatusBarKind(host))
        register(BackdropKind(host))
        register(StatusItemKind(host))
        register(StatusTextKind(host))
        register(StepperKind(host))
        register(SwitchKind(host))
        register(SymbolKind(host))
        register(TextAreaKind(host))
        register(TextFieldKind(host))
        register(TextKind(host))
        register(TilesKind(host))
        register(TokenFieldKind(host))
        register(ToolbarKind(host))
        register(TooltipKind(host))
        register(WindowKind(host))
    }

    private func register(_ kind: any ElementKind) {
        for name in type(of: kind).names {
            precondition(kinds.updateValue(kind, forKey: name) == nil, "Duplicate native element \(name)")
        }
    }
}

extension Host {
    func elementKind(for n: Node) -> (any ElementKind)? {
        if let kind = n.elementKind { return kind }
        guard let name = n.name else { return nil }
        n.elementKind = elements.kinds[name]
        return n.elementKind
    }

    func makeView(_ n: Node) {
        guard n.view == nil, let name = n.name else { return }
        guard let kind = elementKind(for: n) else {
            fatal("<\(name)> is not a native element this host knows")
        }
        Observe.first(name) { LayoutCounts.charging(window(of: n)) { makeView(n, kind) } }
    }

    private func makeView(_ n: Node, _ kind: any ElementKind) {
        defer { if kind.takesFont(n) { joinFonts(n) } }
        guard let view = kind.make(n) else { return }
        n.view = view
        let item = makeItem(for: n, view)
        n.item = item
        kind.layout(n, item)
        window(of: n)?.work.viewCreate += 1
        byView[ObjectIdentifier(view)] = n
        kind.attach(n)
    }

    func setAttr(_ n: Node, _ name: String, _ value: String?, record: Bool = true) {
        if record { recordNodeWrite(n) }
        if let value { n.attrs[name] = value } else { n.attrs.removeValue(forKey: name) }
        if name == "focus-name" { gotFocusName(n) }
        if name == "keymap-down" || name == "keymap-up" { documentKeys.changed(n, asksMenu: name == "keymap-down") }
        LayoutCounts.charging(window(of: n)) { writeAttr(n, name, value, record: record) }
    }

    private func writeAttr(_ n: Node, _ name: String, _ value: String?, record: Bool) {
        let kind = elementKind(for: n)
        if kind?.write(n, name, value, record: record) == true { return }
        if kind?.isPaintOnly(name) != true {
            sizeChanged(n)
        }
        applyAttr(n, name, value)
    }

    func applyAttr(_ n: Node, _ name: String, _ value: String?) {
        LayoutCounts.charging(window(of: n)) { applyToView(n, name, value) }
    }

    private func applyToView(_ n: Node, _ name: String, _ value: String?) {
        // An edit that waits is made to the app's value once the batch is applied.
        if let edits = n.edits, !edits.isEmpty {
            edits.reconsider()
            settling(n)
            if edits.attr == name { return }
        }
        if n.view != nil {
            window(of: n)?.work.attrApply += 1
            switch name {
            case "width", "height":
                guard let item = n.item else { return }
                if name == "width" { item.width = LayoutBound(value, name) } else { item.height = LayoutBound(value, name) }
                (n.view as? Label)?.lengths = (item.width, item.height)
                if name == "height", let picture = n.view as? Picture { picture.height = item.height.exact }
                placeChanged(item)
                return
            case "squeeze":
                guard let item = n.item else { return }
                switch value ?? "standard" {
                case "standard": item.squeeze = item.growsDown ? .scroll : .standard
                case "yield": item.squeeze = .yield
                case "resist": item.squeeze = .resist
                case let other: fatal("squeeze \(other) is not standard, yield or resist")
                }
                placeChanged(item)
                return
            default: break
            }
        }
        // Keep unhandled attributes inert, including native attributes
        // arriving before we give a deferred row its views.
        _ = elementKind(for: n)?.set(n, name, value)
    }

    /// `layout` is false for new state that moves and resizes nothing.
    func refresh(_ owner: Node, layout: Bool = true) {
        window(of: owner)?.work.refresh += 1
        elementKind(for: owner)?.refresh(owner)
        if layout { sizeChanged(owner) }
    }
}
