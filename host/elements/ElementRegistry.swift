import AppKit
import HostCore
import HostObserve

/// How a viewless element responds to a change in its children or text.
enum RefreshOwner {
    case ancestor
    case selfAndAncestor
    case selfOnly
}

/// How an element contributes to its containing window's measurement.
enum WindowLayout {
    case content
    case stack(NSStackView)
    case branch(Node?)
    case viewport(Box, measuresChildren: Bool)
    case flexible

    @MainActor
    static func stack(of node: Node) -> Self {
        guard let stack = node.view as? NSStackView else { return .content }
        return .stack(stack)
    }

    @MainActor
    static func viewport(of node: Node) -> Self {
        guard let box = node.view as? Box else { return .content }
        return .viewport(box, measuresChildren: false)
    }
}

enum StackPlacement {
    case standard
    case spacer
    case constraints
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
    func windowLayout(_ n: Node, in window: WindowHost) -> WindowLayout
    func stackPlacement(_ n: Node) -> StackPlacement

    /// Native lifecycle for descendants of a deferred row.
    var defersNativeChildren: Bool { get }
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
    func windowLayout(_ n: Node, in window: WindowHost) -> WindowLayout { .content }
    func stackPlacement(_ n: Node) -> StackPlacement { .standard }
    var defersNativeChildren: Bool { false }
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
        register(DisclosureKind(host))
        register(DockTileKind(host))
        register(DrawingSurfaceKind(host))
        register(DropdownKind(host))
        register(EditableTextKind(host))
        register(FileElementsKind(host))
        register(FlowKind(host))
        register(FormGridKind(host))
        register(FormRowKind(host))
        register(GroupBoxKind(host))
        register(HoverKind(host))
        register(LabeledKind(host))
        register(LayoutSpacerKind(host))
        register(LevelKind(host))
        register(LinkKind(host))
        register(ListKind(host))
        register(MenuKind(host))
        register(OutlineKind(host))
        register(OverlayKind(host))
        register(PickerKind(host))
        register(PopoverAnchorKind(host))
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
        guard let view = kind.make(n) else { return }
        // Remember the native priorities before width, height and squeeze
        // change them so auto and standard can restore them.
        n.natural = Natural(
            hugWidth: view.contentHuggingPriority(for: .horizontal),
            hugHeight: view.contentHuggingPriority(for: .vertical),
            resist: view.contentCompressionResistancePriority(for: .horizontal))
        n.view = view
        window(of: n)?.work.viewCreate += 1
        byView[ObjectIdentifier(view)] = n
        kind.attach(n)
    }

    func setAttr(_ n: Node, _ name: String, _ value: String?, record: Bool = true) {
        if record { recordNodeWrite(n) }
        if let value { n.attrs[name] = value } else { n.attrs.removeValue(forKey: name) }
        if name == "keymap-down", documentKeys.contains(where: { $0 === n }) { documentKeyChanged(n) }
        LayoutCounts.charging(window(of: n)) { writeAttr(n, name, value, record: record) }
    }

    private func writeAttr(_ n: Node, _ name: String, _ value: String?, record: Bool) {
        let kind = elementKind(for: n)
        if kind?.write(n, name, value, record: record) == true { return }
        if kind?.isPaintOnly(name) != true {
            window(of: n)?.relayout = true
            remeasureFlows(above: n)
        }
        applyAttr(n, name, value)
    }

    func applyAttr(_ n: Node, _ name: String, _ value: String?) {
        LayoutCounts.charging(window(of: n)) { applyToView(n, name, value) }
    }

    private func applyToView(_ n: Node, _ name: String, _ value: String?) {
        if let view = n.view {
            window(of: n)?.work.attrApply += 1
            switch name {
            case "width":
                setLength(view, n, .horizontal, value)
                return
            case "height":
                setLength(view, n, .vertical, value)
                return
            case "squeeze":
                let priority: NSLayoutConstraint.Priority
                switch value ?? "standard" {
                case "standard": priority = n.natural?.resist ?? .init(750)
                case "yield": priority = .init(250)
                case "resist": priority = .init(999)
                case let other: fatal("squeeze \(other) is not standard, yield or resist")
                }
                view.setContentCompressionResistancePriority(priority, for: .horizontal)
                if view is Stack { markChildren(n) }
                return
            default: break
            }
        }
        // Keep unhandled attributes inert, including native attributes
        // arriving before we give a deferred row its views.
        _ = elementKind(for: n)?.set(n, name, value)
    }

    func refresh(_ owner: Node) {
        window(of: owner)?.work.refresh += 1
        elementKind(for: owner)?.refresh(owner)
    }
}
