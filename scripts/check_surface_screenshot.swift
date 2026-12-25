import AppKit

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

guard CommandLine.arguments.count == 2 else { fail("Give the surface fixture PNG.") }
let path = CommandLine.arguments[1]
guard let data = FileManager.default.contents(atPath: path),
      let image = NSBitmapImageRep(data: data),
      image.pixelsWide >= 600, image.pixelsWide % 600 == 0 else { fail("Could not read the 600-point window in \(path).") }
let scale = image.pixelsWide / 600

func color(_ x: Int, _ y: Int) -> NSColor {
    guard y * scale < image.pixelsHigh,
          let pixel = image.colorAt(x: x * scale, y: y * scale)?.usingColorSpace(.sRGB)
    else { fail("Could not read point \(x),\(y) in \(path).") }
    return pixel
}

// Echo starts at (152, 54) below the title bar of the fixture window. These are its
// probes at (30, 30) and (45, 30), followed by an untouched background point.
let titleBar = Int(NSWindow.frameRect(forContentRect: .zero, styleMask: .titled).height)
let marker = color(182, titleBar + 84)
let trail = color(197, titleBar + 84)
let background = color(215, titleBar + 84)
guard marker.alphaComponent > 0.95, marker.redComponent - marker.greenComponent > 0.4
else { fail("The opaque red marker is missing from \(path).") }
let coverage = (background.greenComponent - trail.greenComponent) /
    (background.greenComponent - marker.greenComponent)
guard (0.35...0.62).contains(coverage), trail.redComponent - trail.greenComponent > 0.14
else { fail("The fading red trail in \(path) has unexpected coverage \(coverage).") }
