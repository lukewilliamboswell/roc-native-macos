import AppKit
@testable import HostTestSupport
import ImageIO
@testable import RocHost

@MainActor
enum SpecRecordingTests {
    private final class Swatch: NSView {
        var color = NSColor.red

        override func draw(_ dirtyRect: NSRect) {
            color.setFill()
            dirtyRect.fill()
            NSColor.green.setFill()
            NSRect(x: 0, y: bounds.height / 2, width: bounds.width, height: bounds.height / 2).fill()
        }
    }

    private static func withDirectory(_ test: (URL) throws -> Void) throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: directory) }
        try test(directory)
    }

    private static func withFrames(in directory: URL, format: SpecRecording.Format,
                                   _ test: (SpecRecording) throws -> Void) throws {
        _ = NSApplication.shared
        let bounds = NSRect(x: 0, y: 0, width: 160, height: 80)
        let window = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let view = Swatch(frame: bounds)
        window.contentView = view
        let recording = SpecRecording(directory: directory.path, format: format, width: 32)
        defer { recording.discard() }
        try check(recording.start(), "Could not start recording.")
        try recording.sample(window)
        try recording.sample(window)
        view.color = .blue
        view.needsDisplay = true
        try recording.sample(window)
        try test(recording)
    }

    private static func finish(_ recording: SpecRecording) throws -> (count: Int, duration: Int) {
        var result: Result<(count: Int, duration: Int), Error>?
        Task { @MainActor in
            do { result = .success(try await recording.finish()) }
            catch { result = .failure(error) }
        }
        let deadline = Date().addingTimeInterval(10)
        while result == nil, Date() < deadline {
            _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.005))
        }
        return try require(result, "Recording never completed on the main actor.").get()
    }

    private final class Listener: NSObject, NSWindowDelegate {
        var heard: [String] = []
        func windowDidBecomeKey(_ note: Notification) { heard.append("key") }
        func windowDidResignKey(_ note: Notification) { heard.append("not key") }
        func windowDidBecomeMain(_ note: Notification) { heard.append("main") }
        func windowDidResignMain(_ note: Notification) { heard.append("not main") }
    }

    /// The window is on no screen, and the app hears nothing of its picture.
    private static func pictureShowsTheWholeWindowInFront() throws {
        try withDirectory { directory in
            let batch = [UInt8(0)] + AlertTests.elem("ui-window", 1, in: 0) + AlertTests.attr("startup-size", "300,200", at: 1)
                + AlertTests.elem("ui-checkbox", 2, in: 1) + AlertTests.attr("checked", "true", at: 2)
            try AlertTests.withHost(deferredWindow: false, nativeKeys: true) { host in
                host.apply(batch)
                let window = host.primaryWindow.window, listener = Listener(), before = window.delegate
                window.styleMask.insert(.closable)
                window.delegate = listener
                defer { window.delegate = before }
                /// The colours at the close button, and anywhere in the content.
                @MainActor func take(_ name: String, active: Bool) throws -> (data: Data, close: CGFloat, content: CGFloat) {
                    let (width, height) = try Capture.save(window, active: active, to: directory.path, as: name)
                    let scale = window.backingScaleFactor
                    try check(CGFloat(width) == window.frame.width * scale && CGFloat(height) == window.frame.height * scale,
                              "The picture has \(width) by \(height) pixels for a window of \(window.frame.size).")
                    let data = try Data(contentsOf: directory.appendingPathComponent(name + ".png"))
                    let image = try require(NSBitmapImageRep(data: data), "Could not read \(name).")
                    func colour(_ x: Int, _ y: Int) -> CGFloat {
                        guard let pixel = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return 0 }
                        let parts = [pixel.redComponent, pixel.greenComponent, pixel.blueComponent]
                        return (parts.max() ?? 0) - (parts.min() ?? 0)
                    }
                    let button = try require(window.standardWindowButton(.closeButton), "The window has no close button.")
                    let place = button.convert(button.bounds, to: nil)
                    let top = Int((window.frame.height - window.contentLayoutRect.maxY) * scale)
                    let content = stride(from: top, to: height, by: 2).flatMap { y in stride(from: 0, to: width, by: 2).map { colour($0, y) } }.max() ?? 0
                    return (data, colour(Int(place.midX * scale), Int((window.frame.height - place.midY) * scale)), content)
                }
                let behind = try take("behind", active: false), front = try take("front", active: true), again = try take("again", active: false)
                try check(front.close > 0.4 && front.content > 0.4, "In front, the close button has \(front.close) and the checkbox \(front.content) of colour.")
                try check(behind.close < 0.1 && behind.content < 0.1, "Behind, the close button has \(behind.close) and the checkbox \(behind.content) of colour.")
                try check(behind.data == again.data, "The window stayed as its picture showed it.")
                try check(listener.heard.isEmpty && window.delegate === listener && !window.isKeyWindow && !window.isMainWindow,
                          "The app heard \(listener.heard).")
            }
        }
    }

    /// A sheet that no screen shows, over a dark window. Its picture has the sheet's colour.
    private static func pictureShowsASheet() throws {
        try withDirectory { directory in
            var batch = [UInt8(0)] + AlertTests.elem("ui-window", 1, in: 0)
            batch += AlertTests.attr("startup-size", "300,200", at: 1) + AlertTests.attr("scheme", "dark", at: 1)
            batch += AlertTests.elem("ui-button", 2, in: 1) + AlertTests.elem("ui-sheet", 3, in: 1)
            batch += AlertTests.elem("ui-vstack", 4, in: 3) + AlertTests.attr("width", "fixed:200", at: 4) + AlertTests.attr("height", "fixed:300", at: 4)
            try AlertTests.withHost(deferredWindow: false, nativeKeys: true) { host in
                host.primaryWindow.sheetPresenter = nil
                host.apply(batch)
                let window = host.primaryWindow.window
                let (_, height) = try Capture.save(window, to: directory.path, as: "sheet")
                let data = try Data(contentsOf: directory.appendingPathComponent("sheet.png"))
                let image = try require(NSBitmapImageRep(data: data), "Could not read the picture.")
                try check(CGFloat(height) > window.frame.height * window.backingScaleFactor, "The sheet reaches past the window, and the picture ends at \(height).")
                let pixel = try require(image.colorAt(x: image.pixelsWide / 2, y: height - 40)?.usingColorSpace(.sRGB), "Could not read the sheet.")
                try check(pixel.alphaComponent > 0.9 && pixel.redComponent < 0.4, "The sheet of a dark window is \(pixel).")
            }
        }
    }

    static let cases: [Case] = [
        Case("SpecRecordingTests.pngScalesAndDeduplicates") {
            try withDirectory { directory in
                try withFrames(in: directory, format: .png) { recording in
                    let done = try finish(recording)
                    let names = try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
                    try check(names == ["frame-0001.png", "frame-0002.png", "frames.txt"], "Unexpected outputs: \(names)")
                    let index = try String(contentsOf: directory.appendingPathComponent("frames.txt"), encoding: .utf8)
                    let rows = index.split(separator: "\n").map { $0.split(separator: "\t") }
                    try check(rows.map { $0.first } == ["frame-0001.png", "frame-0002.png"], "Wrong index: \(index)")
                    let times = rows.compactMap { $0.count == 2 ? Int($0[1]) : nil }
                    try check(done.count == 2 && times.count == 2 && times.allSatisfy { $0 > 0 } &&
                              times.reduce(0, +) == done.duration, "Wrong frame count or durations: \(index)")
                    for name in names.prefix(2) {
                        let data = try Data(contentsOf: directory.appendingPathComponent(name))
                        let png = try require(NSBitmapImageRep(data: data), "Could not read \(name).")
                        try check(png.pixelsWide == 32 && png.pixelsHigh == 16, "The frame did not scale proportionally.")
                        let top = try require(png.colorAt(x: 16, y: 2)?.usingColorSpace(.sRGB), "Could not read the top pixel.")
                        let bottom = try require(png.colorAt(x: 16, y: 13)?.usingColorSpace(.sRGB), "Could not read the bottom pixel.")
                        try check(top.greenComponent > 0.5 && bottom.greenComponent < 0.5, "The scaled frame is upside down.")
                    }
                }
            }
        },
        Case("SpecRecordingTests.gifIsCompleteWhenFinishReturns") {
            try withDirectory { directory in
                try withFrames(in: directory, format: .gif) { recording in
                    let output = directory.appendingPathComponent("demo.gif")
                    try check(!FileManager.default.fileExists(atPath: output.path), "GIF was published before finalization.")
                    let done = try finish(recording)
                    let data = try Data(contentsOf: output)
                    let source = try require(CGImageSourceCreateWithData(data as CFData, nil), "Could not read the finished GIF.")
                    try check(data.prefix(6) == Data("GIF89a".utf8) && data.last == 0x3B, "GIF is incomplete.")
                    try check(CGImageSourceGetStatus(source) == .statusComplete && CGImageSourceGetCount(source) == done.count &&
                              done.count == 2, "Completion returned before ImageIO had written both frames.")
                    let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
                    try check(names == ["demo.gif"], "Temporary frames were left behind: \(names)")
                }
            }
        },
        Case("SpecRecordingTests.failedGIFRemovesTemporaryFrames") {
            try withDirectory { directory in
                try withFrames(in: directory, format: .gif) { recording in
                    let output = directory.appendingPathComponent("demo.gif")
                    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: false)
                    do {
                        _ = try finish(recording)
                        throw CheckFailure(message: "Reported success without publishing the GIF.", file: #filePath, line: #line)
                    } catch let error as Capture.Failure {
                        try check(error.message == "could not publish the recording GIF in the output directory", "Wrong error: \(error.message)")
                    }
                    let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
                    try check(names == ["demo.gif"], "Temporary frames were left behind: \(names)")
                }
            }
        },
        Case("SpecRecordingTests.pictureShowsTheWholeWindowInFront") { try pictureShowsTheWholeWindowInFront() },
        Case("SpecRecordingTests.pictureShowsASheet") { try pictureShowsASheet() },
        Case("SpecRecordingTests.aPictureShowsWhatIsBehindAControl") {
            try withDirectory { directory in
                try AlertTests.withHost { host in
                    host.apply(commandBatch(AlertTests.elem("ui-box", 1, in: 0), AlertTests.attr("fill", "adaptive:ffffff:202024", at: 1), AlertTests.elem("ui-vstack", 2, in: 1),
                        AlertTests.elem("ui-color-well", 3, in: 2), AlertTests.attr("value", "336699", at: 3), AlertTests.elem("ui-slider", 4, in: 2), AlertTests.attr("width", "fixed:120", at: 4)))
                    let window = host.primaryWindow.window
                    window.appearance = NSAppearance(named: .darkAqua)
                    _ = try Capture.save(window, to: directory.path, as: "dark")
                    let data = try Data(contentsOf: directory.appendingPathComponent("dark.png"))
                    let picture = try require(NSBitmapImageRep(data: data), "The picture can't be read.")
                    let bytes = try require(picture.bitmapData, "The picture has no pixels.")
                    try check(picture.samplesPerPixel == 4 && !picture.bitmapFormat.contains(.alphaFirst), "The picture has another format.")
                    let holes = (0..<picture.pixelsHigh).reduce(0) { sum, y in
                        sum + (0..<picture.pixelsWide).reduce(0) { bytes[y * picture.bytesPerRow + $1 * 4 + 3] == 255 ? $0 : $0 + 1 }
                    }
                    try check(holes == 0, "\(holes) pixels of the picture show what is behind the window.")
                    let well = try require(host.node(3).view, "Missing the well.")
                    try check(well.alphaValue == 1, "The well stayed hidden.")
                    // The corner of the well is outside its rounded frame, so the box shows there, as above it.
                    let frame = well.convert(well.bounds, to: nil), scale = Double(picture.pixelsWide) / Double(window.frame.width)
                    let top = window.frame.height - frame.maxY
                    let corner = picture.colorAt(x: Int(frame.minX * scale), y: Int(top * scale)), above = picture.colorAt(x: Int(frame.minX * scale), y: Int((top - 4) * scale))
                    try check(corner != nil && corner == above, "The corner of the well is \(String(describing: corner)) and the box above it \(String(describing: above)).")
                }
            }
        },
    ]
}
