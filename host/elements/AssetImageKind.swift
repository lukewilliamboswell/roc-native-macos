import AppKit
import HostCore

@MainActor
final class AssetImageKind: ElementHandler, ElementKind {
    static let names = ["ui-asset-image"]

    func make(_ n: Node) -> NSView? {
        return Picture()  // Assets.swift
    }

    func layout(_ n: Node, _ item: LayoutItem) { item.wraps = true }

    func isPaintOnly(_ attr: String) -> Bool {
        switch attr {
        case "label": return true
        default: return false
        }
    }

    func set(_ n: Node, _ name: String, _ value: String?) -> Bool {
        guard let picture = n.view as? Picture else { return false }
        switch name {
        case "asset":
            picture.show(value ?? "")
        case "scaling":
            picture.scaling = Host.imageScaling(value ?? "fit")
        case "label":
            picture.label(value ?? "")
        default: return false
        }
        return true
    }
}
