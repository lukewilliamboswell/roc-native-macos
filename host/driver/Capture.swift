import AppKit

/// A spec's picture of the window content, made without reading the screen.
@MainActor
enum Capture {
    struct Failure: Error {
        let message: String
    }

    static func validName(_ name: String) -> Bool {
        (1...64).contains(name.utf8.count) && name.lowercased() != "failure" &&
            name.utf8.allSatisfy { byte in
                (65...90).contains(byte) || (97...122).contains(byte) ||
                    (48...57).contains(byte) || byte == 45 || byte == 95
            }
    }

    static func save(_ window: NSWindow, to directory: String, as name: String) throws -> (Int, Int) {
        guard let content = window.contentView else {
            throw Failure(message: "cannot capture zero-sized window")
        }
        content.layoutSubtreeIfNeeded()
        let bounds = content.bounds
        guard bounds.size.width > 0, bounds.size.height > 0 else {
            throw Failure(message: "cannot capture zero-sized window")
        }
        guard let bitmap = content.bitmapImageRepForCachingDisplay(in: bounds),
              let graphics = NSGraphicsContext(bitmapImageRep: bitmap) else {
            throw Failure(message: "could not allocate screenshot bitmap")
        }
        // The bitmap context already maps points to backing pixels. Fill the
        // transparent areas with the native window background before caching.
        content.effectiveAppearance.performAsCurrentDrawingAppearance {
            graphics.cgContext.setFillColor(window.backgroundColor.cgColor)
            graphics.cgContext.fill(content.bounds)
        }
        try cache(content, bounds: bounds, into: bitmap)

        guard let png = bitmap.representation(using: .png, properties: [:]) else {
            throw Failure(message: "could not encode screenshot as PNG")
        }
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        try png.withUnsafeBytes { bytes in
            try NSData(bytes: bytes.baseAddress, length: bytes.count)
                .write(toFile: directory + "/" + name + ".png", options: .atomic)
        }
        let scale = window.backingScaleFactor
        return (Int((bounds.width * scale).rounded(.up)), Int((bounds.height * scale).rounded(.up)))
    }

    /// Let AppKit draw the layers in the same order and clips as the native
    /// views around them. During caching, a surface draws its latest frame
    /// via draw(_:) instead of depending on AppKit to cache its layer.
    private static func cache(_ content: NSView, bounds: NSRect, into bitmap: NSBitmapImageRep) throws {
        let surfaces = visibleSurfaces(in: content)
        let restorations = surfaces.compactMap { $0.prepareCapture() }
        defer { for restore in restorations.reversed() { restore() } }
        content.cacheDisplay(in: bounds, to: bitmap)
        if surfaces.contains(where: { $0.captureReadFailed }) {
            throw Failure(message: "could not read the drawing surface's Metal frame")
        }
    }

    private static func visibleSurfaces(in view: NSView) -> [DrawingSurface] {
        let visible = view.visibleRect
        guard !view.isHidden, visible.size.width > 0, visible.size.height > 0 else { return [] }
        if let surface = view as? DrawingSurface { return [surface] }
        return view.subviews.flatMap(visibleSurfaces(in:))
    }

    static func reason(_ error: Error) -> String {
        let message = (error as? Failure)?.message ?? error.localizedDescription
        return SpecSteps.escape(message)
    }
}

extension Host {
    func screenshot(_ line: SpecSteps.Line) -> Performed {
        guard let directory = specSteps?.captureDirectory else {
            return .failed("screenshot requires an output directory", nil)
        }
        guard line.fields.count == 1, let name = line.fields.first, Capture.validName(name) else {
            return .failed("invalid screenshot name", nil)
        }
        do {
            let (width, height) = try Capture.save(primaryWindow.window, to: directory, as: name)
            emit("@\(line.k) obs")
            emit("|screenshot \(width) \(height)")
            return .next
        } catch {
            return .failed(Capture.reason(error), nil)
        }
    }

    func failureScreenshot() {
        guard let steps = specSteps, steps.captureFailure else { return }
        guard let directory = steps.captureDirectory else {
            say("warning: failure screenshot requires an output directory")
            return
        }
        do {
            _ = try Capture.save(primaryWindow.window, to: directory, as: "failure")
        } catch {
            say("warning: could not save failure screenshot: \(Capture.reason(error))")
        }
    }
}
