import AppKit
@testable import HostCore
@testable import HostTestSupport
@testable import RocHost
import class RocHost.Picture
import ImageIO
import Synchronization

@MainActor
enum AssetPicturesTests {
    /// Decodes wait until the test lets them go, and are counted.
    private final class Decoder: Sendable {
        let decoded = Mutex<[String]>([])
        let gate = DispatchSemaphore(value: 0)
        /// Sizes that fail, as when memory is short.
        let failing: Set<Int>

        init(failing: Set<Int> = []) { self.failing = failing }

        func decode(_ file: PictureFile, _ halvings: Int) -> PictureDecoder.Outcome {
            gate.wait()
            decoded.withLock { $0.append("\(file.path.split(separator: "/").last ?? "") \(halvings)") }
            return failing.contains(halvings) ? .unreadable : PictureDecoder.decode(file, halvings: halvings)
        }

        var names: [String] { decoded.withLock { $0 } }
    }

    private static func fixture(_ name: String) -> String { "tests/apps/assets/assets/\(name)" }

    private static func view(_ pictures: AssetPictures, _ name: String, side: CGFloat, in window: NSWindow) -> Picture {
        let view = Picture(from: pictures)
        view.frame = NSRect(x: 0, y: 0, width: side, height: side)
        window.contentView?.addSubview(view)
        view.show(name)
        return view
    }

    /// Draw the view as AppKit would, at one pixel a point, and return its
    /// middle pixel's alpha.
    @discardableResult
    private static func draw(_ view: Picture) throws -> CGFloat {
        let rep = try require(view.bitmapImageRepForCachingDisplay(in: view.bounds), "No bitmap.")
        view.cacheDisplay(in: view.bounds, to: rep)
        return try require(rep.colorAt(x: rep.pixelsWide / 2, y: rep.pixelsHigh / 2), "No pixel.").alphaComponent
    }

    private static func makeWindow() -> NSWindow {
        NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 400), styleMask: [.borderless], backing: .buffered, defer: true)
    }

    private static func inDirectory(_ body: (URL) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        try body(directory)
    }

    /// A file of `type` with a picture of each size.
    private static func write(_ path: String, _ type: String, _ images: [(Int, Int, [CFString: Any])]) throws {
        let file = try require(CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, type as CFString, images.count, nil), "\(type) can't be written.")
        for (wide, high, properties) in images {
            let pixels = try require(PictureDecoder.canvas(wide, high, in: nil)?.makeImage(), "No picture.")
            CGImageDestinationAddImage(file, pixels, properties as CFDictionary)
        }
        try check(CGImageDestinationFinalize(file), "\(type) was not written.")
    }

    static let cases: [Case] = [
        Case("AssetPicturesTests.aPictureIsDecodedOnceAwayFromTheMainThread") {
            let decoder = Decoder(), pictures = AssetPictures(locate: fixture, decode: decoder.decode), window = makeWindow()
            let first = view(pictures, "icon.png", side: 32, in: window), second = view(pictures, "icon.png", side: 32, in: window)
            first.label("Icon")
            try check(try draw(first) == 0 && draw(second) == 0 && draw(first) == 0, "Something was drawn before the picture was there.")
            try check(first.layoutAnswer(width: nil).width > 0 && first.isAccessibilityElement() && first.accessibilityLabel() == "Icon",
                      "The size or the label waited for the picture.")
            try check(!pictures.isSettled, "Nothing is decoded.")
            decoder.gate.signal()
            try MainLoop.wait { pictures.isSettled }
            try check(try draw(first) > 0 && draw(second) > 0, "The picture was not drawn.")
            try check(decoder.names.count == 1, "One picture was decoded \(decoder.names.count) times.")
            // A view that is made again draws at once.
            let third = view(pictures, "icon.png", side: 32, in: window)
            try check(try draw(third) > 0 && pictures.isSettled, "A picture that is there was not drawn at once.")
        },
        Case("AssetPicturesTests.aLateDecodeDrawsNothingThatIsNotWanted") {
            let decoder = Decoder(), pictures = AssetPictures(locate: fixture, decode: decoder.decode), window = makeWindow()
            let changed = view(pictures, "icon.png", side: 32, in: window), gone = view(pictures, "icon.png", side: 200, in: window)
            try draw(changed)
            try draw(gone)
            changed.show("mark.pdf")
            try draw(changed)
            gone.removeFromSuperview()
            try check(pictures.isSettled, "A picture that nobody wants is still waited for.")
            decoder.gate.signal()
            decoder.gate.signal()
            // The queue has done all that it was given.
            AssetPictures.queue.sync {}
            var done = false
            MainActorHop.post { done = true }
            try MainLoop.wait { done }
            try check(changed.shown == nil && gone.shown == nil && pictures.keptBytes == 0, "A late picture replaced a newer one, or was kept.")
            // At most the one that had begun.
            try check(decoder.names.count <= 1, "Pictures that nobody wants were decoded: \(decoder.names).")
        },
        Case("AssetPicturesTests.theOldPictureStaysUntilTheLargerOneIsThere") {
            let decoder = Decoder(), pictures = AssetPictures(locate: fixture, decode: decoder.decode), window = makeWindow()
            let picture = view(pictures, "icon.png", side: 32, in: window)
            try draw(picture)
            decoder.gate.signal()
            try MainLoop.wait { pictures.isSettled }
            try draw(picture)
            let small = try require(picture.shown, "No picture.")
            picture.setFrameSize(NSSize(width: 300, height: 300))
            try check(try draw(picture) > 0 && picture.shown === small, "The old picture went before the new one was there.")
            decoder.gate.signal()
            try MainLoop.wait { pictures.isSettled }
            try draw(picture)
            let large = try require(picture.shown, "No picture.")
            try check(large !== small && large.bytes > small.bytes, "The larger view kept the small picture.")
            // Another view draws the large one at once, and then its own.
            let other = view(pictures, "icon.png", side: 100, in: window)
            try check(try draw(other) > 0 && other.shown === large, "A larger picture that is there was not drawn.")
            decoder.gate.signal()
            try MainLoop.wait { pictures.isSettled }
            try draw(other)
            let own = try require(other.shown, "No picture.")
            try check(own !== large && own.bytes < large.bytes && picture.shown === large, "A small view goes on drawing a large picture.")
            try check(decoder.names.count == 3, "Three sizes took \(decoder.names.count) decodes.")
        },
        Case("AssetPicturesTests.whatIsShownOutlivesTheLimit") {
            let decoder = Decoder(), pictures = AssetPictures(budget: 1, locate: fixture, decode: decoder.decode), window = makeWindow()
            for _ in 0..<4 { decoder.gate.signal() }
            // Each is larger than the limit by itself, and the last one stays.
            let picture = view(pictures, "icon.png", side: 32, in: window)
            try draw(picture)
            try MainLoop.wait { pictures.isSettled }
            for _ in 0..<3 { try draw(picture) }
            let first = try require(picture.shown, "No picture.")
            try check(pictures.keptBytes == first.bytes, "The picture used last was let go of.")
            let larger = view(pictures, "icon.png", side: 200, in: window)
            try draw(larger)
            try MainLoop.wait { pictures.isSettled }
            try draw(larger)
            try check(pictures.keptBytes == larger.shown?.bytes, "The limit does not hold.")
            let same = view(pictures, "icon.png", side: 32, in: window)
            try check(try draw(same) > 0 && same.shown === first && decoder.names.count == 2, "A picture on the screen was decoded again.")
        },
        Case("AssetPicturesTests.aViewThatComesBackAsksAgain") {
            let decoder = Decoder(), pictures = AssetPictures(locate: fixture, decode: decoder.decode), window = makeWindow()
            let picture = view(pictures, "icon.png", side: 32, in: window)
            try draw(picture)
            picture.removeFromSuperview()
            try check(pictures.isSettled, "A view without a window waits for a picture.")
            picture.needsDisplay = false
            window.contentView?.addSubview(picture)
            try check(picture.needsDisplay, "A view that came back is not drawn.")
            try draw(picture)
            decoder.gate.signal()
            decoder.gate.signal()
            try MainLoop.wait { pictures.isSettled }
            try check(try draw(picture) > 0, "A view that came back stays empty.")
        },
        Case("AssetPicturesTests.aSizeThatCannotBeMadeLeavesTheOther") {
            // 200 points take fewer than 3 halvings, and 32 more, on any screen.
            let decoder = Decoder(failing: [0, 1, 2]), pictures = AssetPictures(locate: fixture, decode: decoder.decode), window = makeWindow()
            for _ in 0..<4 { decoder.gate.signal() }
            let picture = view(pictures, "icon.png", side: 32, in: window)
            try draw(picture)
            try MainLoop.wait { pictures.isSettled }
            try draw(picture)
            let small = try require(picture.shown, "No picture.")
            picture.setFrameSize(NSSize(width: 200, height: 200))
            let other = view(pictures, "icon.png", side: 200, in: window)
            for _ in 0..<3 {
                try draw(picture)
                try draw(other)
                try MainLoop.wait { pictures.isSettled }
            }
            try check(picture.shown === small && other.shown === small, "The picture that is there is not drawn.")
            try check(decoder.names.count == 2, "A size that failed was tried again: \(decoder.names).")
        },
        Case("AssetPicturesTests.aFileThatChangesLeavesThePicture") {
            for replaced in [false, true] {
                try inDirectory { directory in
                    let path = directory.appendingPathComponent("icon.png").path
                    try FileManager.default.copyItem(atPath: fixture("icon.png"), toPath: path)
                    let pictures = AssetPictures(locate: { _ in path }), window = makeWindow()
                    let picture = view(pictures, "icon.png", side: 32, in: window), late = view(pictures, "late.png", side: 32, in: window)
                    try draw(picture)
                    try MainLoop.wait { pictures.isSettled }
                    try FileManager.default.removeItem(atPath: path)
                    if replaced { try write(path, "public.png", [(8, 8, [:])]) }
                    picture.setFrameSize(NSSize(width: 200, height: 200))
                    for _ in 0..<2 {
                        try draw(picture)
                        try draw(late)
                        try MainLoop.wait { pictures.isSettled }
                    }
                    try check(try draw(picture) > 0, "The picture went with its file.")
                    // Nothing was made of it before, and the app goes on.
                    try check(try draw(late) == 0 && late.layoutAnswer(width: nil) == picture.layoutAnswer(width: nil), "A place moved, or shows another file.")
                }
            }
        },
        Case("AssetPicturesTests.aPictureOfAnotherAssetGoesWhenTheNewOneFails") {
            try inDirectory { directory in
                for name in ["old.png", "new.png"] {
                    try FileManager.default.copyItem(atPath: fixture("icon.png"), toPath: directory.appendingPathComponent(name).path)
                }
                let pictures = AssetPictures(locate: { directory.appendingPathComponent($0).path }), window = makeWindow()
                let picture = view(pictures, "old.png", side: 32, in: window)
                try draw(picture)
                try MainLoop.wait { pictures.isSettled }
                picture.show("new.png")
                try FileManager.default.removeItem(at: directory.appendingPathComponent("new.png"))
                try check(try draw(picture) > 0, "The old picture went before it was known that no new one comes.")
                try MainLoop.wait { pictures.isSettled }
                try check(try draw(picture) == 0 && picture.shown == nil, "The old picture stands for the new one.")
            }
        },
        Case("AssetPicturesTests.aPlaceFillsWhenAnotherViewGetsThePicture") {
            // The same size, and another.
            for side in [32.0, 200] {
                try inDirectory { directory in
                    let path = directory.appendingPathComponent("icon.png").path
                    try FileManager.default.copyItem(atPath: fixture("icon.png"), toPath: path)
                    let pictures = AssetPictures(locate: { _ in path }), window = makeWindow()
                    let first = view(pictures, "icon.png", side: 32, in: window)
                    try FileManager.default.removeItem(atPath: path)
                    try draw(first)
                    try MainLoop.wait { pictures.isSettled }
                    try check(try draw(first) == 0, "A file that is gone was drawn.")
                    first.needsDisplay = false
                    try FileManager.default.copyItem(atPath: fixture("icon.png"), toPath: path)
                    try draw(view(pictures, "icon.png", side: side, in: window))
                    try MainLoop.wait { pictures.isSettled }
                    try check(first.needsDisplay, "The first view does not hear of the picture.")
                    try check(try draw(first) > 0, "The first view stays empty.")
                }
            }
        },
        // The pages of a new file are in memory only once something reads them.
        Case("AssetPicturesTests.theSizeOfALargePictureNeedsOnlyItsHeader") {
            try inDirectory { directory in
                let length = 64 << 20
                @MainActor func read(_ name: String, _ body: @MainActor (String) -> Void) throws -> Int {
                    let path = directory.appendingPathComponent(name).path
                    try write(path, "public.tiff", [(64, 32, [:])])
                    let file = try require(FileHandle(forWritingAtPath: path), "No file.")
                    try file.truncate(atOffset: UInt64(length))
                    body(path)
                    let pages = try require(mmap(nil, length, PROT_READ, MAP_SHARED, open(path, O_RDONLY), 0), "No memory.")
                    defer { munmap(pages, length) }
                    var here = [CChar](repeating: 0, count: length / Int(getpagesize()))
                    try check(mincore(pages, length, &here) == 0, "The pages can't be counted.")
                    return here.count { $0 & 1 != 0 } * Int(getpagesize())
                }
                var size = CGSize.zero
                let header = try read("header.tiff") { size = AssetPictures(locate: { $0 }).source($0).size }
                let whole = try read("whole.tiff") { _ = try? Data(contentsOf: URL(fileURLWithPath: $0)) }
                try check(size == CGSize(width: 64, height: 32), "The size is \(size).")
                try check(whole == length && header < length / 16, "The size took \(header) bytes, and the whole file \(whole).")
            }
        },
        // AppKit gave the sizes before, and an app's layout depends on them.
        Case("AssetPicturesTests.theHeaderGivesTheSizeThatAppKitGives") {
            let fine: [CFString: Any] = [kCGImagePropertyDPIWidth: 144, kCGImagePropertyDPIHeight: 144]
            let files: [(String, [(Int, Int, [CFString: Any])])] = [
                ("public.png", [(40, 20, [:])]), ("public.png", [(40, 20, fine)]),
                ("public.jpeg", [(40, 20, [kCGImagePropertyDPIWidth: 300, kCGImagePropertyDPIHeight: 150])]),
                ("public.jpeg", [(40, 20, [kCGImagePropertyOrientation: 6])]), ("public.jpeg", [(40, 20, [kCGImagePropertyOrientation: 3])]),
                ("public.jpeg", [(40, 20, [kCGImagePropertyOrientation: 8])]), ("com.microsoft.bmp", [(40, 20, [:])]),
                ("com.compuserve.gif", [(40, 20, [:]), (40, 20, [:])]),
                ("public.tiff", [(16, 16, [:]), (32, 32, fine)]), ("public.tiff", [(64, 64, [:]), (16, 16, [:])]),
                ("com.apple.icns", [(16, 16, [:]), (128, 128, [:])]),
            ]
            try inDirectory { directory in
                for (index, (type, images)) in files.enumerated() {
                    let path = directory.appendingPathComponent("\(index)").path
                    try write(path, type, images)
                    let file = try require(PictureFile(header: path), "\(type) has no header.")
                    let image = try require(NSImage(contentsOfFile: path), "AppKit can't read \(type).")
                    let largest = try require(PictureDecoder.largest(of: image), "No bitmap.")
                    try check(abs(file.size.width - image.size.width) < 0.01 && abs(file.size.height - image.size.height) < 0.01
                        && file.wide == largest.pixelsWide && file.high == largest.pixelsHigh,
                              "\(type) \(images): \(file), and AppKit says \(image.size).")
                    guard case .decoded = PictureDecoder.decode(file, halvings: 0) else { return try check(false, "\(type) \(images) is not decoded.") }
                }
            }
            try check(PictureFile(header: fixture("mark.pdf")) == nil, "A PDF has pixels.")
        },
        Case("AssetPicturesTests.aColourSpaceThatTakesNoPixelsGivesWayToSRGB") {
            let lab = try require(CGColorSpace(name: CGColorSpace.genericLab), "No colour space.")
            for space in [nil, lab] {
                let canvas = try require(PictureDecoder.canvas(4, 4, in: space), "Nothing to draw into.")
                try check(canvas.colorSpace?.model == .rgb, "The pixels are not RGB.")
            }
        },
        Case("AssetPicturesTests.theLargestOfSeveralSizesIsUsed") {
            let image = NSImage(size: NSSize(width: 16, height: 16))
            for side in [16, 64, 32] {
                let rep = try require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
                                                       hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0), "No bitmap.")
                image.addRepresentation(rep)
            }
            try check(PictureDecoder.largest(of: image)?.pixelsWide == 64, "A small picture was taken.")
        },
        // The work grows with the pictures and not with how often they draw.
        Case("AssetPicturesTests.eachFileIsReadAndDecodedOnce") {
            try inDirectory { directory in for count in [4, 16, 64] {
                var located = 0
                let decoder = Decoder(), window = makeWindow()
                let pictures = AssetPictures(locate: { located += 1; return directory.appendingPathComponent($0).path }, decode: decoder.decode)
                var views: [Picture] = []
                for index in 0..<count {
                    let name = "copy-\(count)-\(index).png"
                    try FileManager.default.copyItem(atPath: fixture("icon.png"), toPath: directory.appendingPathComponent(name).path)
                    views.append(view(pictures, name, side: 16, in: window))
                    views.append(view(pictures, name, side: 16, in: window))
                    decoder.gate.signal()
                }
                for _ in 0..<3 {
                    for view in views { try draw(view) }
                    try MainLoop.wait { pictures.isSettled }
                }
                try check(located == count && decoder.names.count == count && Set(decoder.names).count == count, "\(count) pictures took \(decoder.names.count) decodes.")
            } }
        },
        Case("AssetPicturesTests.anUnreadableFileIsAValue") {
            let whole = try Data(contentsOf: URL(fileURLWithPath: fixture("icon.png")))
            try inDirectory { directory in
                let path = directory.appendingPathComponent("cut.png")
                try whole.prefix(200).write(to: path)
                let file = PictureFile(path: path.path, size: CGSize(width: 1, height: 1), wide: 1024, high: 1024)
                guard case .unreadable = PictureDecoder.decode(file, halvings: 0) else {
                    return try check(false, "200 bytes of a file were decoded.")
                }
            }
        },
        Case("AssetPicturesTests.halvingsCoverTheView") {
            let file = PictureFile(path: "", size: CGSize(width: 10, height: 10), wide: 1024, high: 512)
            for (wide, high, expected) in [(1024.0, 512.0, 0), (513, 10, 0), (512, 256, 1), (60, 60, 3), (1, 1, 9), (0, 0, 9), (5000, 5000, 0)] {
                try check(file.halvings(toCover: wide, high) == expected, "\(wide) x \(high) took \(file.halvings(toCover: wide, high)) halvings.")
            }
        },
    ]
}
