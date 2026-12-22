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
    ]
}
