// A spec's drawing steps, and the surfaces the page shows.

import AppKit
import HostCore
import HostDrawing

extension Host {
    /// A spec's drawing steps and expectations (cli/Spec.roc, docs/specs.adoc);
    /// nil for a verb that is not one of them.
    func drawingStep(_ line: SpecSteps.Line) -> Performed? {
        let clock = FrameClock.shared
        let f = line.fields
        switch line.verb {
        case "frame":
            // `(frame MS)` (a 60 Hz refresh, 16.667, if none): the manual
            // clock on by MS, and one frame for each display-paced surface on it.
            guard clock.manual else { return .failed("frame needs the manual frame clock, not (frame-clock display)", nil) }
            let arg = f.first ?? ""
            let ms = arg.isEmpty ? 1000.0 / 60 : (Double(arg) ?? -1)
            guard ms >= 0, ms.isFinite else { return .failed("frame takes milliseconds, not \(arg)", nil) }
            clock.advance(ms / 1000)
        case "frame-clock":
            switch f.first ?? "" {
            case "display": clock.use(manual: false)
            case "manual": clock.use(manual: true)
            default: return .failed("frame-clock is manual or display, not \(f.first ?? "")", nil)
            }
        case "step-source":
            // `(step-source "NAME" N)`: a synthetic source on by N steps.
            guard let name = f.first, let source = SyntheticSource.named[name], let count = Int(f.count > 1 ? f[1] : "1"), count >= 1
            else { return .failed("step-source names no synthetic source; they are \(SurfaceSources.shared.names.joined(separator: ", "))", nil) }
            source.step(count)
            for s in allSurfaces() where !s.ticking && s.reads(name) { s.wantFrame() }
        case "repaint":
            // Redraw every surface now, as AppKit may at any time.
            for s in allSurfaces() { s.display() }
        case "window-size":
            guard f.count == 2, let w = Double(f[0]), let h = Double(f[1]), w > 0, h > 0 else { return .failed("window-size needs a width and a height", nil) }
            let size = NSSize(width: w, height: h)
            guard !specWindow.keepsSizeForItsState else {
                return .failed("the window is \(specWindow.state.rawValue), so it can't be resized; use (set-window-state normal) first", nil)
            }
            if specWindow.panes == nil {
                specWindow.resizeForSpec(size)
            } else if let stopped = specWindow.dragCorner(to: size) {
                return stopped.isLost ? .lostDrag(stopped.reason) : .failed(stopped.reason, nil)
            }
        case "screen-size":
            // The window from here on has room for this much content, as on
            // a screen this size, and the page scrolls what does not fit.
            guard let size = SpecScreen.size(f) else { return .failed("screen-size needs a width and a height", nil) }
            SpecScreen.room = size
            specWindow.refit()
            specWindow.window.contentView?.layoutSubtreeIfNeeded()
        case "renderer":
            // Surfaces that ask for Metal draw with this renderer from here on
            // (`metal` without a device is Core Graphics).
            guard let chosen = SurfaceRenderer.named(f.first ?? "") else { return .failed("renderer is metal, cg or auto, not \(f.first ?? "")", nil) }
            SurfaceRenderer.choice = chosen
            for s in allSurfaces() { s.updateRenderer() }
            if chosen != .cg { return .later { await Host.metalReady() } }
        case "require-metal":
            // The rest of the spec needs a GPU: without one (or with
            // `ROC_SURFACE_RENDERER=cg`, to check this) the run ends here,
            // and the tool judges nothing after it.
            let forced = Settings.current.surfaceRenderer == "cg"
            if forced { return .skipped("ROC_SURFACE_RENDERER=cg") }
            return .later {
                let ready = await Host.metalReady()
                guard case .next = ready else { return ready }
                return MetalSetup.shared.renderer == nil ? .skipped("no Metal device") : .next
            }
        case "bench-surfaces":
            // N frames of a trail at three sizes with each renderer,
            // reported on standard error and never judged.
            let n = Int(f.first ?? "") ?? 100
            return .later { [self] in
                let ready = await Host.metalReady()
                if case .next = ready { benchSurfaces(n) }
                return ready
            }
        case "drag", "wheel", "pinch", "hover-at":
            let (parts, rest) = Host.locator(f)
            let (node, miss) = locateOne(parts, as: "drawing surface")
            guard let node else { return miss }
            if let blocked = blockedInteraction(at: node) { return blocked }
            guard let surface = node.view as? DrawingSurface else { return .failed("\(Host.describe(parts)) is not a drawing surface", nil) }
            return hand(line.verb, rest, on: surface, Host.describe(parts))
        case "probe":
            // The colour a surface shows at a point, from its top-left, in
            // percent of red, green, blue and opacity.
            let (parts, rest) = Host.locator(f)
            let found = locate(parts)
            guard found.nodes.count == 1, let s = found.nodes[0].view as? DrawingSurface else {
                return .failed("found \(found.nodes.isEmpty ? "no" : "\(found.nodes.count) of") \(Host.describe(parts)), looking for a drawing surface; a step acts on exactly one", found)
            }
            guard rest.count == 2, let x = Double(rest[0]), let y = Double(rest[1]) else { return .failed("probe needs x and y", nil) }
            let v = s.probe(x, y)
            emit("@\(line.k) obs")
            for (name, value) in zip(["r", "g", "b", "a"], v) { emit("|\(name) \(value)") }
        case "surfaces":
            emit("@\(line.k) obs")
            emit("|shown \(allSurfaces().count)")
            emit("|ticking \(clock.tickingCount)")
            emit("|time \(SpecSteps.decimal(clock.manualTime * 1000))")
        default:
            return nil
        }
        return .next
    }

    /// What a hand does on a surface. The mouse comes as events of AppKit's. A scroll and a
    /// pinch begin with what such an event says: nothing public makes one for a pinch, and
    /// `SurfaceGesturesTests` gives the surface real events for a scroll.
    private func hand(_ verb: String, _ fields: [String], on surface: DrawingSurface, _ name: String) -> Performed {
        let v = fields.compactMap { Double($0) }
        guard v.count >= (verb == "hover-at" ? 2 : 3), let window = surface.window, let content = window.contentView else { return .failed("\(verb) needs numbers", nil) }
        content.layoutSubtreeIfNeeded()
        let start = NSPoint(x: v[0], y: v[1]), inWindow = surface.convert(start, to: nil)
        guard surface.bounds.contains(start), let hit = content.hitTest(content.superview?.convert(inWindow, from: nil) ?? inWindow) else {
            return .failed("\(name) is not at \(fields[0]),\(fields[1])", nil)
        }
        guard hit === surface else { return .failed("something covers \(name) at \(fields[0]),\(fields[1])", nil) }
        switch verb {
        case "drag":
            guard v.count == 5 else { return .failed("drag needs x0 y0 x1 y1 moves", nil) }
            func event(_ type: NSEvent.EventType, _ x: Double, _ y: Double) -> NSEvent? {
                NSEvent.mouseEvent(with: type, location: surface.convert(NSPoint(x: x, y: y), to: nil), modifierFlags: [],
                                   timestamp: HostClock.seconds(HostClock.now()), windowNumber: window.windowNumber, context: nil,
                                   eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)
            }
            guard let down = event(.leftMouseDown, v[0], v[1]), receive(down) != nil else { return .failed("the press was not taken", nil) }
            let press = beginPress(down)
            hit.mouseDown(with: down)
            if let press { endPress(press) }
            if v[0] != v[2] || v[1] != v[3] {
                for i in 1...max(1, Int(v[4])) {
                    let part = Double(i) / max(1, v[4])
                    if let move = event(.leftMouseDragged, v[0] + (v[2] - v[0]) * part, v[1] + (v[3] - v[1]) * part) { hit.mouseDragged(with: move) }
                }
            }
            if let up = event(.leftMouseUp, v[2], v[3]) { hit.mouseUp(with: up) }
        case "wheel":
            guard v.count == 4, fields.count == 5 else { return .failed("wheel needs x y dx dy and a unit", nil) }
            let events: [SurfaceScroll] = switch fields[4] {
            case "lines": [SurfaceScroll(x: v[2], y: v[3], isPrecise: false)]
            case "flick": [SurfaceScroll(flick: .began), SurfaceScroll(x: v[2], y: v[3], flick: .changed)]
            default: [SurfaceScroll(phase: .began), SurfaceScroll(x: v[2], y: v[3], phase: .changed), SurfaceScroll(phase: .ended)]
            }
            for event in events where !surface.scroll(event, at: start) {
                return .failed(fields[4] == "flick" ? "no scroll of \(name) came before the flick" : "\(name) doesn't hear scrolling", nil)
            }
        case "hover-at":
            guard surface.hearsInput?(.hover) == true, let owner = self.window(for: window) else { return .failed("\(name) doesn't hear the pointer move", nil) }
            moveSpecPointer(to: inWindow, in: owner)
        default:
            let hears = surface.pinch(by: 0, phase: .began, at: start) && surface.pinch(by: v[2] / 100 - 1, phase: .changed, at: start)
            guard hears, surface.pinch(by: 0, phase: .ended, at: start) else { return .failed("\(name) doesn't hear pinching", nil) }
        }
        return .next
    }

    /// Wait for the setup of Metal, which a Mac without a device ends too.
    private static func metalReady() async -> Performed {
        await MetalSetup.shared.done()
        return MetalSetup.shared.failure.map { .failed("Metal could not be set up: \($0)", nil) } ?? .next
    }

    private func benchSurfaces(_ n: Int) {
        DrawingSurface.bench(frames: n) { say($0) }
        // And each surface running shaders, its own frame, GPU time alone.
        for s in allSurfaces() {
            for (w, h) in [(1600, 1000), (2560, 1664), (2880, 1800)] {
                guard let (mean, most) = s.benchShaders(frames: n, width: w, height: h) else { continue }
                say("bench shaders \"\(s.label)\" \(w)x\(h) px: gpu \(SpecSteps.decimal(mean, 2)) ms mean, \(SpecSteps.decimal(most, 2)) ms most a frame")
            }
        }
    }

    /// A source's change redraws the on-demand surfaces that read it.
    func watchSurfaceSources() {
        SurfaceSources.shared.onChange = { [weak self] name in
            for s in self?.allSurfaces() ?? [] where !s.ticking && s.reads(name) { s.wantFrame() }
        }
    }

    func allSurfaces() -> [DrawingSurface] {
        var found: [DrawingSurface] = []
        root.walk { if let s = $0.view as? DrawingSurface { found.append(s) } }
        return found
    }
}
