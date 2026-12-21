import AppKit

@MainActor
final class DrawingSurfaceKind: ElementHandler, ElementKind {
    static let names = ["ui-surface"]

    func make(_ n: Node) -> NSView? {
        guard let host else { return nil }
        let surface = DrawingSurface()  // Drawing.swift
        surface.host = host
        // The shader status, as the surface's `shader` event, after the
        // turn or frame that changed it.
        surface.onShaderStatus = { [weak host, weak n] status in
            host?.post { [weak host, weak n] in
                guard let host, host.canTurn(), let n, let view = n.view,
                      host.byView[ObjectIdentifier(view)] === n else { return }
                host.dispatch("shader", at: n, text: status)
            }
        }
        host.watchSurfaceSources()
        return surface
    }

    func isPaintOnly(_ attr: String) -> Bool {
        switch attr {
        case "scene", "background", "pacing", "trail", "reset", "space", "label", "details", "regions": return true
        default: return false
        }
    }

    func set(_ n: Node, _ name: String, _ value: String?) -> Bool {
        guard let surface = n.view as? DrawingSurface, DrawingSurface.attributes.contains(name) else { return false }
        surface.apply(name, value)
        return true
    }

    func detach(_ n: Node) {
        guard let surface = n.view as? DrawingSurface else { return }
        surface.onShaderStatus = nil
        surface.host = nil
    }
}
