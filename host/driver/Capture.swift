import AppKit
import HostCore
import HostDrawing
import HostObserve
import ImageIO

/// A spec's picture of a window with its title bar, its sheet and its popovers, made
/// without reading the screen.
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

    static func save(_ window: NSWindow, active: Bool = true, to directory: String, as name: String) throws -> (Int, Int) {
        let bitmap = try bitmap(of: window, active: active, isWhole: true)
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        try writePNG(bitmap, to: directory + "/" + name + ".png", subject: "screenshot")
        return (bitmap.pixelsWide, bitmap.pixelsHigh)
    }

    /// `isWhole` makes room for a sheet or a popover that reaches past the window.
    private static func bitmap(of window: NSWindow, active: Bool, isWhole: Bool) throws -> NSBitmapImageRep {
        let owner = (window.contentView as? ContentView)?.windowHost
        let sheet = owner?.sheets.drivenSheet?.content.window
        // A sheet has the keyboard, and its window stays the main one.
        let picture = try picture(of: window, isKey: active && sheet == nil, isMain: active)
        var panels = try owner.map(popovers) ?? []
        if let sheet {
            let content = try self.picture(of: sheet, isKey: active, isMain: false, contentOnly: true)
            let place = NSRect(x: (window.frame.width - content.size.width) / 2, y: window.contentLayoutRect.maxY - content.size.height,
                               width: content.size.width, height: content.size.height)
            panels.append(Panel(picture: content, frame: place, appearance: sheet.effectiveAppearance))
            if let inner = (sheet.contentView as? ContentView)?.windowHost {
                panels += try popovers(of: inner).map {
                    Panel(picture: $0.picture, frame: $0.frame.offsetBy(dx: place.minX, dy: place.minY), appearance: $0.appearance)
                }
            }
        }
        guard !panels.isEmpty, let content = window.contentView else { return picture }
        let bounds = NSRect(origin: .zero, size: picture.size)
        var (left, bottom, right, top) = (0.0, 0.0, bounds.width, bounds.height)
        // One point more, for the line around a panel.
        for frame in panels.map(\.frame) where isWhole {
            (left, bottom) = (min(left, (frame.minX - 1).rounded(.down)), min(bottom, (frame.minY - 1).rounded(.down)))
            (right, top) = (max(right, (frame.maxX + 1).rounded(.up)), max(top, (frame.maxY + 1).rounded(.up)))
        }
        let whole = try emptyBitmap(NSSize(width: right - left, height: top - bottom), like: content)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: whole)
        picture.draw(in: bounds.offsetBy(dx: -left, dy: -bottom))
        for panel in panels { draw(panel, at: panel.frame.offsetBy(dx: -left, dy: -bottom)) }
        return whole
    }

    /// What stands over a window, in the window's own coordinates.
    private struct Panel {
        let picture: NSBitmapImageRep
        let frame: NSRect
        let appearance: NSAppearance
    }

    private static func draw(_ panel: Panel, at frame: NSRect) {
        let shape = NSBezierPath(roundedRect: frame, xRadius: 10, yRadius: 10)
        panel.appearance.performAsCurrentDrawingAppearance {
            NSGraphicsContext.saveGraphicsState()
            shape.addClip()
            panel.picture.draw(in: frame)
            NSGraphicsContext.restoreGraphicsState()
            NSColor.separatorColor.setStroke()
            shape.stroke()
        }
    }

    /// AppKit shows no popover in a spec, so each has its content and its place here,
    /// and no arrow.
    private static func popovers(of owner: WindowHost) throws -> [Panel] {
        let gap = 8.0
        return try owner.popovers.compactMap { popover in
            guard popover.nativeWindow == nil, let holder = popover.presentedHolder, let anchor = popover.anchorView,
                  anchor.window != nil else { return nil }
            let look = anchor.effectiveAppearance, size = holder.frame.size
            let before = holder.appearance
            if holder.effectiveAppearance.name != look.name { holder.appearance = look }
            defer { if holder.appearance !== before { holder.appearance = before } }
            holder.layoutSubtreeIfNeeded()
            let bitmap = try emptyBitmap(size, like: anchor)
            try cache(holder, bounds: holder.bounds, into: bitmap, on: .windowBackgroundColor)
            let place = anchor.convert(anchor.bounds, to: nil)
            var origin = NSPoint(x: place.midX - size.width / 2, y: place.midY - size.height / 2)
            switch popover.node.popoverEdge(for: anchor) {
            case .minX: origin.x = place.minX - size.width - gap
            case .maxX: origin.x = place.maxX + gap
            case .minY where anchor.isFlipped, .maxY where !anchor.isFlipped: origin.y = place.maxY + gap
            default: origin.y = place.minY - size.height - gap
            }
            return Panel(picture: bitmap, frame: NSRect(origin: origin, size: size), appearance: look)
        }
    }

    /// A clear bitmap of this size with the pixels and colours of the view's window.
    private static func emptyBitmap(_ size: NSSize, like view: NSView) throws -> NSBitmapImageRep {
        guard size.width > 0, size.height > 0, let bitmap = view.bitmapImageRepForCachingDisplay(in: NSRect(origin: .zero, size: size)) else {
            throw Failure(message: "could not allocate screenshot bitmap")
        }
        return bitmap
    }

    /// A view leaves clear what the window behind it would paint.
    private static func fill(_ bitmap: NSBitmapImageRep, with color: NSColor, in appearance: NSAppearance) throws {
        guard let graphics = NSGraphicsContext(bitmapImageRep: bitmap) else { throw Failure(message: "could not allocate screenshot bitmap") }
        appearance.performAsCurrentDrawingAppearance {
            graphics.cgContext.setFillColor(color.cgColor)
            graphics.cgContext.fill(NSRect(origin: .zero, size: bitmap.size))
        }
    }

    private static func picture(of window: NSWindow, isKey: Bool, isMain: Bool, contentOnly: Bool = false) throws -> NSBitmapImageRep {
        // The view around the content draws the title bar and the toolbar.
        guard let content = window.contentView, let view = contentOnly ? content : content.superview else {
            throw Failure(message: "cannot capture zero-sized window")
        }
        view.layoutSubtreeIfNeeded()
        let bounds = view.bounds
        guard bounds.size.width > 0, bounds.size.height > 0 else {
            throw Failure(message: "cannot capture zero-sized window")
        }
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: bounds) else {
            throw Failure(message: "could not allocate screenshot bitmap")
        }
        try showing(window, isKey: isKey, isMain: isMain) {
            try cache(view, bounds: bounds, into: bitmap, on: contentOnly ? window.backgroundColor : nil)
        }
        return bitmap
    }

    /// Draw the window as one that is in front, or behind. AppKit changes the looks of its
    /// controls in `becomeKey` and `becomeMain`. Nobody else hears of it: without its
    /// delegate the window tells the app nothing.
    private static func showing(_ window: NSWindow, isKey: Bool, isMain: Bool, _ draw: () throws -> Void) throws {
        guard let window = window as? HostWindow else { return try draw() }
        let (wasKey, wasMain, delegate) = (window.isKeyWindow, window.isMainWindow, window.delegate)
        func become(_ key: Bool, _ main: Bool) {
            let (hadKey, hadMain) = (window.isKeyWindow, window.isMainWindow)
            window.pictured = (key, main)
            if hadMain != main { main ? window.becomeMain() : window.resignMain() }
            if hadKey != key { key ? window.becomeKey() : window.resignKey() }
        }
        window.delegate = nil
        // AppKit gives a title bar its line when the window is first drawn in front, and one
        // that is behind now was there before. A point of it is enough.
        if !isKey, !isMain, let frame = window.contentView?.superview {
            become(true, true)
            let point = NSRect(x: 0, y: 0, width: 1, height: 1)
            if let bitmap = frame.bitmapImageRepForCachingDisplay(in: point) { frame.cacheDisplay(in: point, to: bitmap) }
        }
        become(isKey, isMain)
        let rows = emphasizeRows(in: window, isKey: isKey)
        defer {
            for (row, was) in rows { row.isEmphasized = was }
            become(wasKey, wasMain)
            window.pictured = nil
            window.delegate = delegate
        }
        try draw()
    }

    /// AppKit draws the selection of the table with the keyboard in the accent colour, but
    /// updates the rows only of a window on the screen.
    private static func emphasizeRows(in window: NSWindow, isKey: Bool) -> [(NSTableRowView, Bool)] {
        var changed: [(NSTableRowView, Bool)] = []
        func visit(_ view: NSView) {
            if let table = view as? NSTableView {
                let isEmphasized = isKey && window.firstResponder === table
                table.enumerateAvailableRowViews { row, _ in
                    if row.isEmphasized != isEmphasized {
                        changed.append((row, row.isEmphasized))
                        row.isEmphasized = isEmphasized
                    }
                }
            }
            for child in view.subviews { visit(child) }
        }
        if let content = window.contentView { visit(content) }
        return changed
    }

    private static func writePNG(_ bitmap: NSBitmapImageRep, to path: String, subject: String) throws {
        guard let png = bitmap.representation(using: .png, properties: [:]) else {
            throw Failure(message: "could not encode \(subject) as PNG")
        }
        try png.withUnsafeBytes { bytes in
            try NSData(bytes: bytes.baseAddress, length: bytes.count)
                .write(toFile: path, options: .atomic)
        }
    }

    /// Compare tightly packed pixels in a common color space before encoding.
    /// Return a new frame only when the dimensions or pixels changed.
    static func record(_ window: NSWindow, width: Int, after previous: Frame?, to path: String) throws -> Frame? {
        let bitmap = try bitmap(of: window, active: true, isWhole: false)
        let bounds = NSRect(origin: .zero, size: bitmap.size)
        let scaledHeight = (bounds.height * CGFloat(width) / bounds.width).rounded()
        guard scaledHeight <= CGFloat(65_535) else {
            throw Failure(message: "could not scale the recording frame")
        }
        let height = max(1, Int(scaledHeight))
        let rowBytes = width * 4
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: rowBytes, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let pixels = context.data else {
            throw Failure(message: "could not allocate recording bitmap")
        }
        context.interpolationQuality = .high
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        let drawn = bitmap.draw(in: CGRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.restoreGraphicsState()
        guard drawn else { throw Failure(message: "could not scale the recording frame") }
        let bytes = NSData(bytes: pixels, length: height * rowBytes)
        if let previous, previous.height == height, previous.bytes.isEqual(bytes) { return nil }
        guard let scaled = context.makeImage() else {
            throw Failure(message: "could not create the scaled recording frame")
        }
        try writePNG(NSBitmapImageRep(cgImage: scaled), to: path, subject: "recording frame")
        return Frame(height: height, bytes: bytes)
    }

    struct Frame {
        let height: Int
        let bytes: NSData
    }

    /// Draw the view on `ground`, if it doesn't paint its own.
    ///
    /// The thumb of a slider and the frame of a colour well replace the pixels below
    /// them, because AppKit draws them for a layer of their own. In one bitmap they
    /// leave holes. What lies behind the control goes into them, as the screen shows it.
    private static func cache(_ view: NSView, bounds: NSRect, into bitmap: NSBitmapImageRep, on ground: NSColor?) throws {
        try cacheOnce(view, bounds: bounds, into: bitmap, on: ground)
        let controls = visible(in: view) { $0 is NSSlider || $0 is NSColorWell }
        guard !controls.isEmpty, let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return }
        let shown = controls.map(\.alphaValue)
        controls.forEach { $0.alphaValue = 0 }
        defer { for (control, alpha) in zip(controls, shown) { control.alphaValue = alpha } }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        for control in controls {
            let rect = view.backingAlignedRect(control.convert(control.visibleRect, to: view), options: .alignAllEdgesOutward).intersection(bounds)
            guard !rect.isEmpty else { continue }
            let behind = try emptyBitmap(rect.size, like: view)
            try cacheOnce(view, bounds: rect, into: behind, on: ground)
            let y = view.isFlipped ? bounds.maxY - rect.maxY : rect.minY - bounds.minY
            // AppKit can leave another context current after it draws the views.
            NSGraphicsContext.current = context
            behind.draw(in: NSRect(x: rect.minX - bounds.minX, y: y, width: rect.width, height: rect.height), from: .zero,
                        operation: .destinationOver, fraction: 1, respectFlipped: false, hints: nil)
        }
    }

    /// Let AppKit draw the layers in the same order and clips as the native
    /// views around them. During caching, a surface draws its latest frame
    /// via draw(_:) instead of depending on AppKit to cache its layer.
    private static func cacheOnce(_ content: NSView, bounds: NSRect, into bitmap: NSBitmapImageRep, on ground: NSColor?) throws {
        if let ground { try fill(bitmap, with: ground, in: content.effectiveAppearance) }
        let surfaces = visible(in: content) { $0 is DrawingSurface }.compactMap { $0 as? DrawingSurface }
        let restorations = surfaces.compactMap { $0.prepareCapture() }
        defer { for restore in restorations.reversed() { restore() } }
        content.cacheDisplay(in: bounds, to: bitmap)
        if surfaces.contains(where: { $0.captureReadFailed }) {
            throw Failure(message: "could not read the drawing surface's Metal frame")
        }
    }

    private static func visible(in view: NSView, _ wanted: (NSView) -> Bool) -> [NSView] {
        let visible = view.visibleRect
        guard !view.isHidden, visible.size.width > 0, visible.size.height > 0 else { return [] }
        return wanted(view) ? [view] : view.subviews.flatMap { self.visible(in: $0, wanted) }
    }

    static func reason(_ error: Error) -> String {
        let message = (error as? Failure)?.message ?? error.localizedDescription
        return SpecSteps.escape(message)
    }
}

/// The same recording follows the window through reloads. Keep only the
/// previous frame's pixels in memory and spool the distinct frames as PNGs.
@MainActor
final class SpecRecording {
    enum Format: String { case gif, png }

    private let width: Int
    private let directory: String
    private let format: Format
    private var scratch: String?
    private var began: UInt64?
    private var samples = 0
    private var previous: Capture.Frame?
    private var frames: [(name: String, at: Int)] = []
    var sampler: Task<Void, Never>?

    init(directory: String, format: Format, width: Int) {
        self.directory = directory
        self.format = format
        self.width = width
    }

    func start() -> Bool {
        guard began == nil else { return false }
        began = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)
        return true
    }

    private func elapsed() throws -> Int {
        guard let began else { return 0 }
        let nanoseconds = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) - began
        guard nanoseconds < 120_000_000_000 else {
            throw Capture.Failure(message: "recording exceeded 120 seconds")
        }
        return Int((nanoseconds + 500_000) / 1_000_000)
    }

    func sample(_ window: NSWindow) throws {
        let at = try elapsed()
        guard samples < 1_200 else {
            throw Capture.Failure(message: "recording exceeded 1,200 samples")
        }
        samples += 1
        if samples == 1 {
            try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
            if format == .gif {
                let path = directory + "/.recording-\(ProcessInfo.processInfo.processIdentifier)"
                guard mkdir(path, 0o700) == 0 else {
                    throw Capture.Failure(message: "could not create the recording's temporary frame directory")
                }
                scratch = path
            }
        }
        let number = String(frames.count + 1)
        let name = "frame-" + String(repeating: "0", count: 4 - number.count) + number + ".png"
        let path = (scratch ?? directory) + "/" + name
        var frame: Capture.Frame?
        try Observe.excludingHarness {
            frame = try autoreleasepool(invoking: { try Capture.record(window, width: width, after: previous, to: path) })
        }
        if let frame {
            previous = frame
            frames.append((name, at))
        }
        _ = try elapsed()
    }

    func discard() {
        sampler?.cancel()
        sampler = nil
        if let scratch { try? FileManager.default.removeItem(atPath: scratch) }
        scratch = nil
        previous = nil
    }

    func finish() async throws -> (count: Int, duration: Int) {
        sampler?.cancel()
        defer { discard() }
        previous = nil
        let end = try elapsed()
        guard !frames.isEmpty else { throw Capture.Failure(message: "no frames captured") }
        let timed = frames.indices.map { index in
            let next = index + 1 < frames.count ? frames[index + 1].at : end
            let ms = max(1, next - frames[index].at)
            // GIF stores delays in hundredths of a second.
            let delay = format == .gif ? max(10, ((ms + 5) / 10) * 10) : ms
            return TimedFrame(name: frames[index].name, milliseconds: delay)
        }
        if let scratch {
            let output = directory + "/demo.gif"
            let queue = DispatchQueue(label: "roc-native-macos.record", qos: .userInitiated)
            let failure: Capture.Failure? = await withCheckedContinuation { continuation in
                queue.async {
                    continuation.resume(returning: Self.encodeGIF(timed, from: scratch, to: output))
                }
            }
            if let failure { throw failure }
        } else {
            let lines = timed.map { "\($0.name)\t\($0.milliseconds)\n" }.joined()
            try lines.utf8CString.withUnsafeBufferPointer { bytes in
                try NSData(bytes: bytes.baseAddress, length: bytes.count - 1)
                    .write(toFile: directory + "/frames.txt", options: .atomic)
            }
        }
        return (timed.count, timed.reduce(0) { $0 + $1.milliseconds })
    }

    private struct TimedFrame: Sendable {
        let name: String
        let milliseconds: Int
    }

    private nonisolated static func encodeGIF(_ frames: [TimedFrame], from scratch: String,
                                              to output: String) -> Capture.Failure? {
        let temporary = scratch + "/demo.gif"
        let url = NSURL(fileURLWithPath: temporary)
        guard let destination = CGImageDestinationCreateWithURL(url, "com.compuserve.gif" as CFString, frames.count, nil) else {
            return .init(message: "could not create the recording GIF")
        }
        let gif = kCGImagePropertyGIFDictionary as String
        let loop = kCGImagePropertyGIFLoopCount as String
        let delayTime = kCGImagePropertyGIFDelayTime as String
        let uncached = [kCGImageSourceShouldCache as String: false] as CFDictionary
        CGImageDestinationSetProperties(destination, [gif: [loop: 0]] as CFDictionary)
        for frame in frames {
            let added = autoreleasepool {
                let input = NSURL(fileURLWithPath: scratch + "/" + frame.name)
                guard let source = CGImageSourceCreateWithURL(input, uncached),
                      let image = CGImageSourceCreateImageAtIndex(source, 0, uncached) else { return false }
                let delay = Double(frame.milliseconds) / 1000
                CGImageDestinationAddImage(destination, image, [gif: [delayTime: delay]] as CFDictionary)
                return true
            }
            guard added else { return .init(message: "could not read a temporary recording frame") }
        }
        guard CGImageDestinationFinalize(destination) else {
            return .init(message: "could not finalize the recording GIF")
        }
        guard setGIFVersion(temporary) else {
            return .init(message: "could not set the recording GIF version")
        }
        guard renameat(AT_FDCWD, temporary, AT_FDCWD, output) == 0 else {
            return .init(message: "could not publish the recording GIF in the output directory")
        }
        return nil
    }

    /// ImageIO can write an 87a header with looping and delay extensions.
    /// Both extensions require 89a, so correct the header before publication.
    private nonisolated static func setGIFVersion(_ path: String) -> Bool {
        guard let file = fopen(path, "r+b") else { return false }
        var header = [UInt8](repeating: 0, count: 6)
        let count = header.withUnsafeMutableBytes { fread($0.baseAddress, 1, $0.count, file) }
        let version = String(decoding: header, as: UTF8.self)
        var ready = count == header.count && version == "GIF89a"
        if count == header.count, version == "GIF87a", fseeko(file, 0, SEEK_SET) == 0 {
            ready = fwrite("GIF89a", 1, header.count, file) == header.count
        }
        let status = fclose(file)
        return ready && status == 0
    }
}

extension Host {
    func screenshot(_ line: SpecSteps.Line) -> Performed {
        guard let directory = specSteps?.captureDirectory else {
            return .failed("screenshot requires an output directory", nil)
        }
        guard let name = line.fields.first, Capture.validName(name), line.fields.count == 1 || line.fields.dropFirst() == ["inactive"] else {
            return .failed("invalid screenshot name", nil)
        }
        do {
            var size = (0, 0)
            try Observe.excludingHarness {
                size = try Capture.save(specWindow.window, active: line.fields.count == 1, to: directory, as: name)
            }
            emit("@\(line.k) obs")
            emit("|screenshot \(size.0) \(size.1)")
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
            try Observe.excludingHarness { _ = try Capture.save(specWindow.window, to: directory, as: "failure") }
        } catch {
            say("warning: could not save failure screenshot: \(Capture.reason(error))")
        }
    }
}
