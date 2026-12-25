import AppKit

/// Draws what AppKit draws in the accent colour in another colour. AppKit has no property for the colour of
/// a progress bar. The rest of the control is grey, and so is all of it in a window behind another one. A grey stays as it
/// is, and a pixel at the edge of the accent colour gets as much of the other one as it had of that.
enum AccentSwap {
    /// The least difference between the parts of a colour, of 255, by which it is no grey.
    private static let leastColor = 40.0

    /// Runs `drawing` into a picture of its own, and puts that into `view` with `color` in the place of the accent colour.
    @MainActor
    static func draw(_ color: NSColor, in view: NSView, _ drawing: () -> Void) {
        let bounds = view.bounds, scale = max(1, view.window?.backingScaleFactor ?? 1)
        let (wide, high) = (Int((bounds.width * scale).rounded(.up)), Int((bounds.height * scale).rounded(.up)))
        guard wide > 0, high > 0, let color = color.usingColorSpace(.sRGB), let space = CGColorSpace(name: CGColorSpace.sRGB),
              let picture = CGContext(data: nil, width: wide, height: high, bitsPerComponent: 8, bytesPerRow: wide * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = picture.data else { return drawing() }
        picture.scaleBy(x: scale, y: scale)
        if view.isFlipped {
            picture.translateBy(x: 0, y: CGFloat(high) / scale)
            picture.scaleBy(x: 1, y: -1)
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: picture, flipped: view.isFlipped)
        drawing()
        NSGraphicsContext.restoreGraphicsState()
        swap(UnsafeMutableBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: wide * high * 4),
             for: [color.redComponent, color.greenComponent, color.blueComponent].map { Double($0) * 255 })
        guard let image = picture.makeImage() else { return }
        let size = NSSize(width: CGFloat(wide) / scale, height: CGFloat(high) / scale)
        NSImage(cgImage: image, size: size).draw(in: NSRect(origin: bounds.origin, size: size), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    /// The pixels are premultiplied sRGB. The most colourful one is all accent colour.
    static func swap(_ pixels: UnsafeMutableBufferPointer<UInt8>, for color: [Double]) {
        var most = leastColor, accent: [Double] = []
        for at in stride(from: 0, to: pixels.count, by: 4) {
            let (red, green, blue) = (Double(pixels[at]), Double(pixels[at + 1]), Double(pixels[at + 2]))
            let range = max(red, green, blue) - min(red, green, blue)
            if range > most { (most, accent) = (range, [red, green, blue].map { $0 * 255 / Double(pixels[at + 3]) }) }
        }
        guard accent.count == 3 else { return }
        let grey = accent.reduce(0, +) / 3, apart = accent.map { $0 - grey }, length = apart.reduce(0) { $0 + $1 * $1 }
        for at in stride(from: 0, to: pixels.count, by: 4) {
            let share = (0..<3).reduce(0) { $0 + Double(pixels[at + $1]) * apart[$1] } / length
            guard share > 0.004 else { continue }
            for part in 0..<3 {
                let shown = Double(pixels[at + part]) + share * (color[part] - accent[part])
                pixels[at + part] = UInt8(max(0, min(Double(pixels[at + 3]), shown)).rounded())
            }
        }
    }
}
