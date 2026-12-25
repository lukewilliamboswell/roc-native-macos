import AppKit
import HostCore
import HostDrawing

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
                host.dispatch("shader", at: n, text: status, event: .passing)
            }
        }
        surface.hearsInput = { [weak n] input in n?.listeners[input.rawValue] != nil }
        surface.onInput = { [weak host, weak n] input, text, report in
            guard let host, let n else { return }
            host.dispatch(input.rawValue, at: n, text: text, event: report == .action ? .action : .passing,
                          order: report == .earlier ? .nextTurn : .immediate)
        }
        // A picture that only lies over another view, as a readout does.
        surface.letsPointerThrough = { [weak n] in
            guard let n, n.parent?.name == "ui-overlay", n.attrs["label"]?.isEmpty != false else { return false }
            return n.listeners.keys.allSatisfy { SurfaceInput(rawValue: $0) == nil }
        }
        surface.hearsSize = { [weak n] in n?.listeners["size"] != nil }
        surface.onSize = { [weak host, weak n] width, height in
            guard let host, let n else { return }
            host.dispatch("size", at: n, size: (width, height), event: .report)
        }
        host.watchSurfaceSources()
        return surface
    }

    func isPaintOnly(_ attr: String) -> Bool {
        switch attr {
        case "scene", "background", "pacing", "trail", "reset", "space", "label", "details", "regions",
             "shader-warp", "shader-composite", "shader-params", "shader-colors": return true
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
        surface.hearsInput = nil
        surface.onInput = nil
        surface.hearsSize = nil
        surface.letsPointerThrough = nil
        surface.onSize = nil
        surface.host?.movement.forget(surface)
        surface.host = nil
    }
}

extension Host: SurfacePage {
    package var isRetired: Bool { turnQueue.retired }
    package var isDriven: Bool { specSteps != nil }
    package func countMarks(_ count: Int, drawnIn surface: DrawingSurface) { LayoutCounts.countMarks(count, drawnIn: surface) }
    package func observationID(of window: NSWindow?) -> Int64 { self.window(for: window)?.observationID ?? 0 }
    package func isMinimized(_ window: NSWindow) -> Bool { self.window(for: window)?.state == .minimized }
}
