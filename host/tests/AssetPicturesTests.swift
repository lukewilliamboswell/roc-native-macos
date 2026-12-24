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

    private static func view(_ pictures: Pictures, _ name: String, side: CGFloat, in window: NSWindow) -> Picture {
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

    /// Whether any pixel of the view has a colour.
    private static func isDrawn(_ view: Picture) throws -> Bool {
        let rep = try require(view.bitmapImageRepForCachingDisplay(in: view.bounds), "No bitmap.")
        view.cacheDisplay(in: view.bounds, to: rep)
        return (0..<rep.pixelsWide).contains { x in (0..<rep.pixelsHigh).contains { (rep.colorAt(x: x, y: $0)?.alphaComponent ?? 0) > 0 } }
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
            let canvas = try require(PictureDecoder.canvas(wide, high, in: nil), "Nothing to draw into.")
            canvas.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
            canvas.fill(CGRect(x: 0, y: 0, width: wide, height: high))
            let pixels = try require(canvas.makeImage(), "No picture.")
            CGImageDestinationAddImage(file, pixels, properties as CFDictionary)
        }
        try check(CGImageDestinationFinalize(file), "\(type) was not written.")
    }

    private static func range(_ path: String, _ start: UInt64 = 0, _ length: UInt64? = nil) throws -> FileRange {
        let entry = try require(FileEntry.open(path).file, "The file can't be opened.")
        return FileRange(entry: entry, start: start, length: length ?? entry.size)
    }

    /// Read and decode as `Pictures` does, without its queue.
    private static func decode(_ range: FileRange, _ file: PictureFile? = nil, _ halvings: Int = 0, limit: Int = FilePictures.maxPixels) -> PictureDecoder.Outcome {
        switch FilePictures.read(range, FileJob()) {
        case .refused(let why): .refused(why)
        case .passed: .passed
        case .bytes(let bytes): FilePictures.decode(bytes, range, file, halvings, limit: limit)
        }
    }

    private static func refusal(_ outcome: PictureDecoder.Outcome) -> PictureRefusal? {
        if case .refused(let why) = outcome { why } else { nil }
    }

    static let cases: [Case] = [
        Case("AssetPicturesTests.aPictureIsDecodedOnceAwayFromTheMainThread") {
            let decoder = Decoder(), pictures = Pictures(locate: fixture, decode: decoder.decode), window = makeWindow()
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
            let decoder = Decoder(), pictures = Pictures(locate: fixture, decode: decoder.decode), window = makeWindow()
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
            Pictures.queue.sync {}
            var done = false
            MainActorHop.post { done = true }
            try MainLoop.wait { done }
            try check(changed.shown == nil && gone.shown == nil && pictures.keptBytes == 0, "A late picture replaced a newer one, or was kept.")
            // At most the one that had begun.
            try check(decoder.names.count <= 1, "Pictures that nobody wants were decoded: \(decoder.names).")
        },
        Case("AssetPicturesTests.theOldPictureStaysUntilTheLargerOneIsThere") {
            let decoder = Decoder(), pictures = Pictures(locate: fixture, decode: decoder.decode), window = makeWindow()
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
            let decoder = Decoder(), pictures = Pictures(budget: 1, locate: fixture, decode: decoder.decode), window = makeWindow()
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
            let decoder = Decoder(), pictures = Pictures(locate: fixture, decode: decoder.decode), window = makeWindow()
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
            let decoder = Decoder(failing: [0, 1, 2]), pictures = Pictures(locate: fixture, decode: decoder.decode), window = makeWindow()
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
                    let pictures = Pictures(locate: { _ in path }), window = makeWindow()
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
                let pictures = Pictures(locate: { directory.appendingPathComponent($0).path }), window = makeWindow()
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
                    let pictures = Pictures(locate: { _ in path }), window = makeWindow()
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
                let header = try read("header.tiff") { size = Pictures(locate: { $0 }).source($0).size }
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
                let pictures = Pictures(locate: { located += 1; return directory.appendingPathComponent($0).path }, decode: decoder.decode)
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
        Case("AssetPicturesTests.aPhotoIsUprightAndTakesItsSizeLater") {
            try inDirectory { directory in
                let path = directory.appendingPathComponent("photo.jpg").path, pictures = Pictures(), window = makeWindow()
                try write(path, "public.jpeg", [(64, 32, [kCGImagePropertyOrientation: 6])])
                let photo = Picture(from: pictures)
                var measured = 0
                photo.onMeasure = { measured += 1 }
                photo.show(try range(path))
                window.contentView?.addSubview(photo)
                try check(photo.layoutAnswer(width: nil).width == 0 && !pictures.isSettled, "The size was read on the main thread.")
                try MainLoop.wait { pictures.isSettled }
                try check(measured == 1 && photo.pixels == (32, 64) && photo.layoutAnswer(width: 16).height == 32, "The photo has \(photo.pixels).")
                photo.frame = NSRect(x: 0, y: 0, width: 32, height: 64)
                try draw(photo)
                try MainLoop.wait { pictures.isSettled }
                try check(try draw(photo) > 0, "The photo is not drawn.")
                // A second handle of the file has the picture at once.
                let again = Picture(from: pictures)
                again.frame = photo.frame
                window.contentView?.addSubview(again)
                again.show(try range(path))
                try check(try draw(again) > 0 && pictures.isSettled, "The photo was read again.")
            }
        },
        Case("AssetPicturesTests.noPictureIsMadeLongerThanTheBound") {
            for (wide, high, halvings) in [(8192, 100, 0), (8193, 100, 1), (16320, 12240, 1), (12240, 16400, 2), (100_000, 2, 4)] {
                let file = PictureFile(path: "", size: CGSize(width: wide, height: high), wide: wide, high: high, index: 0)
                try check(file.halvings(toCover: CGFloat(wide), CGFloat(high)) == halvings, "\(wide) x \(high) is halved \(file.halvings(toCover: CGFloat(wide), CGFloat(high))) times.")
            }
        },
        Case("AssetPicturesTests.aFileThatIsNoPictureIsAValue") {
            try inDirectory { directory in
                let words = directory.appendingPathComponent("words.png").path, large = directory.appendingPathComponent("large.png").path
                try Data("No picture.".utf8).write(to: URL(fileURLWithPath: words))
                try write(large, "public.png", [(64, 32, [:])])
                let gone = try range(large), vector = try range(fixture("mark.pdf"))
                try check(refusal(decode(vector)) == .notAPicture, "A PDF is a picture.")
                try check(refusal(decode(try range(words))) == .notAPicture, "Words are a picture.")
                try check(refusal(decode(try range(words, 3, 0))) == .notAPicture, "Nothing is a picture.")
                try check(refusal(decode(gone, limit: 64 * 32 - 1)) == .tooLarge, "A large picture was taken.")
                guard case .measured(let file) = decode(gone, limit: 64 * 32) else { return try check(false, "No size.") }
                try FileHandle(forWritingAtPath: large)?.truncate(atOffset: 60)
                try check(refusal(decode(gone)) == .unreadable && refusal(decode(gone, file, 0)) == .unreadable,
                          "A file that changed was read.")
            }
        },
        Case("AssetPicturesTests.aPictureCanBeAPartOfAFile") {
            try inDirectory { directory in
                let inner = directory.appendingPathComponent("inner.png").path, outer = directory.appendingPathComponent("outer").path
                try write(inner, "public.png", [(64, 32, [:])])
                let bytes = try Data(contentsOf: URL(fileURLWithPath: inner))
                try (Data(repeating: 7, count: 1000) + bytes + Data(repeating: 7, count: 1000)).write(to: URL(fileURLWithPath: outer))
                let part = try range(outer, 1000, UInt64(bytes.count))
                guard case .measured(let file) = decode(part), case .decoded(let pixels, _) = decode(part, file, 1) else {
                    return try check(false, "The part is no picture.")
                }
                try check(pixels.width == 32 && pixels.height == 16, "The part has \(pixels.width) x \(pixels.height).")
            }
        },
        Case("AssetPicturesTests.aViewNeverShowsTheFileThatItHadBefore") {
            try inDirectory { directory in
                let first = directory.appendingPathComponent("first.png").path, second = directory.appendingPathComponent("second.png").path
                try write(first, "public.png", [(64, 64, [:])])
                try write(second, "public.png", [(32, 32, [:])])
                let gate = DispatchSemaphore(value: 0), window = makeWindow()
                let pictures = Pictures(readFile: { range, job, holdsPlace in
                    gate.wait()
                    return FilePictures.read(range, job, holdsPlace)
                })
                let view = Picture(from: pictures)
                view.frame = NSRect(x: 0, y: 0, width: 32, height: 32)
                window.contentView?.addSubview(view)
                @MainActor func finish() throws {
                    for _ in 0..<2 {
                        gate.signal()
                        try MainLoop.wait { pictures.isSettled }
                        try draw(view)
                    }
                }
                view.show(try range(first))
                try finish()
                try check(try draw(view) > 0, "The first file is not drawn.")
                view.show(try range(second))
                try check(view.shown == nil && view.pixels == (0, 0), "The view still has the first file.")
                try check(try draw(view) == 0, "The view drew the first file for the second.")
                try finish()
                try check(view.pixels == (32, 32) && view.shown?.file.wide == 32, "The second file is not drawn.")
                // A picture that comes late is of no use to a view that has another file by then.
                let third = directory.appendingPathComponent("third.png").path
                try write(third, "public.png", [(16, 16, [:])])
                view.show(try range(third))
                view.show(try range(second))
                try check(try draw(view) > 0 && view.shown?.file.wide == 32 && pictures.isSettled, "A picture that is there was not drawn.")
                view.show(nil)
                try check(view.shown == nil && view.pixels == (0, 0), "A view without a file shows one.")
                gate.signal()
            }
        },
        Case("AssetPicturesTests.aFileThatIsRefusedCanBeGivenAgain") {
            try inDirectory { directory in
                let words = directory.appendingPathComponent("words.png").path, pictures = Pictures(), window = makeWindow(), view = Picture(from: pictures)
                try Data("No picture.".utf8).write(to: URL(fileURLWithPath: words))
                view.frame = NSRect(x: 0, y: 0, width: 32, height: 32)
                window.contentView?.addSubview(view)
                var heard: [PictureRefusal] = []
                view.onRefusal = { heard.append($0) }
                for count in 1...2 {
                    view.show(try range(words))
                    try MainLoop.wait { pictures.isSettled }
                    for _ in 0..<2 { try check(try isDrawn(view), "The symbol is not drawn.") }
                    try check(heard == Array(repeating: .notAPicture, count: count) && view.isRefused && pictures.isSettled, "The app heard \(heard).")
                }
            }
        },
        Case("AssetPicturesTests.aFileThatChangesUnderItsPictureLeavesIt") {
            try inDirectory { directory in
                let path = directory.appendingPathComponent("photo.png").path, pictures = Pictures(), window = makeWindow(), view = Picture(from: pictures)
                try write(path, "public.png", [(256, 256, [:])])
                view.frame = NSRect(x: 0, y: 0, width: 16, height: 16)
                window.contentView?.addSubview(view)
                var heard = 0
                view.onRefusal = { _ in heard += 1 }
                view.show(try range(path))
                for _ in 0..<2 {
                    try MainLoop.wait { pictures.isSettled }
                    try draw(view)
                }
                let small = try require(view.shown, "No picture.")
                try FileHandle(forWritingAtPath: path)?.truncate(atOffset: 60)
                view.setFrameSize(NSSize(width: 200, height: 200))
                for _ in 0..<3 {
                    try draw(view)
                    try MainLoop.wait { pictures.isSettled }
                }
                try check(view.shown === small && heard == 0, "The picture went with its file.")
            }
        },
        Case("AssetPicturesTests.aFileOverTheLimitIsNotRead") {
            try inDirectory { directory in
                let path = directory.appendingPathComponent("film.png").path
                try write(path, "public.png", [(64, 32, [:])])
                let size = try range(path).length
                func reads(_ body: (FileJob) throws -> Void) rethrows -> Int64 {
                    let work = RequestCounts()
                    try body(FileJob(counting: RequestWork(total: work)))
                    return work.read().fileReadBytes
                }
                let over = try reads {
                    guard case .refused(.tooLarge) = FilePictures.read(try range(path), $0, limit: Int(size) - 1) else { return try check(false, "It was taken.") }
                }
                try check(over == 0, "\(over) bytes of a file over the limit were read.")
                guard case .bytes = FilePictures.read(try range(path), FileJob(), limit: Int(size)) else { return try check(false, "A file at the limit was refused.") }
                // A film can be under the limit, and its first bytes tell.
                try FileHandle(forWritingAtPath: path)?.truncate(atOffset: 0)
                try FileHandle(forWritingAtPath: path)?.truncate(atOffset: 1 << 20)
                let film = try reads {
                    guard case .refused(.notAPicture) = FilePictures.read(try range(path), $0) else { return try check(false, "Zeros are a picture.") }
                }
                try check(film <= Int64(FilePictures.head), "\(film) bytes of a file that is no picture were read.")
            }
        },
        Case("AssetPicturesTests.aReadThatLostItsPlaceStops") {
            try inDirectory { directory in
                let path = directory.appendingPathComponent("large.png").path, work = RequestCounts()
                try write(path, "public.png", [(64, 32, [:])])
                try FileHandle(forWritingAtPath: path)?.truncate(atOffset: UInt64(8 * FilePictures.piece))
                var asked = 0
                let read = FilePictures.read(try range(path), FileJob(counting: RequestWork(total: work))) {
                    asked += 1
                    return asked < 3
                }
                guard case .passed = read else { return try check(false, "The read went on.") }
                try check(work.read().fileReadBytes <= Int64(FilePictures.head + 2 * FilePictures.piece), "\(work.read().fileReadBytes) bytes were read.")
            }
        },
        Case("AssetPicturesTests.aResolutionThatMakesNoSenseDoesNotCount") {
            for (wide, high, across, down, expected) in [
                (20.0, 10.0, 72.0, 72.0, CGSize(width: 20, height: 10)), (20, 10, 144, 72, CGSize(width: 10, height: 10)), (20, 10, 0, 0, CGSize(width: 20, height: 10)), (1, 40, 144, 144, CGSize(width: 0.5, height: 20)),
                (20, 10, 2.3e-10, 2.3e-10, CGSize(width: 20, height: 10)), (20, 10, 2.3e-10, 4.3e9, CGSize(width: 20, height: 10)),
                (20, 10, .infinity, .nan, CGSize(width: 20, height: 10)), (16_384, 8192, 0, 0, CGSize(width: 8192, height: 4096)), (100_000, 2, 0, 0, CGSize(width: 8192, height: 1)),
            ] {
                let size = PictureFile.points(wide, high, at: across, down)
                try check(size == expected, "\(wide) x \(high) at \(across) x \(down) is \(size).")
            }
        },
        // Both reads stand still and wake together. One is decoded at a time, and the other one's bytes don't wait for it.
        Case("AssetPicturesTests.readsThatStalledAreDecodedOneAtATime") {
            try inDirectory { directory in
                let jobs = FileJobs(on: DispatchQueue(label: "pictures", attributes: .concurrent), places: 1, later: { _ in })
                let began = DispatchSemaphore(value: 0), slow = DispatchSemaphore(value: 0), decoding = DispatchSemaphore(value: 0), go = DispatchSemaphore(value: 0)
                let reads = Atomic(0), decodes = Atomic(0), most = Atomic(0)
                let pictures = Pictures(files: jobs, readFile: { range, job, holdsPlace in
                    if reads.add(1, ordering: .sequentiallyConsistent).newValue <= 2 {
                        began.signal()
                        slow.wait()
                    }
                    return FilePictures.read(range, job, holdsPlace)
                }, decodeFile: { bytes, range, file, halvings in
                    let now = decodes.add(1, ordering: .sequentiallyConsistent).newValue
                    most.max(now, ordering: .sequentiallyConsistent)
                    decoding.signal()
                    go.wait()
                    decodes.subtract(1, ordering: .sequentiallyConsistent)
                    return FilePictures.decode(bytes, range, file, halvings)
                })
                var views: [Picture] = [], measured = 0
                for name in ["first.png", "second.png", "third.png"] {
                    let path = directory.appendingPathComponent(name).path, view = Picture(from: pictures)
                    try write(path, "public.png", [(32, 32, [:])])
                    view.onMeasure = { measured += 1 }
                    view.show(try range(path))
                    views.append(view)
                }
                for stalled in 1...2 {
                    began.wait()
                    while jobs.load.stalled < stalled { jobs.lookNow() }
                }
                // The third has the place, and is decoded while the others return.
                decoding.wait()
                for _ in 0..<2 { slow.signal() }
                try MainLoop.wait { jobs.load == (1, 0, 2) }
                try check(decodes.load(ordering: .sequentiallyConsistent) == 1 && reads.load(ordering: .sequentiallyConsistent) == 3, "A read that lost its turn went on.")
                for _ in 0..<3 { go.signal() }
                try MainLoop.wait { pictures.isSettled }
                try check(measured == 3 && views.allSatisfy { !$0.isRefused } && reads.load(ordering: .sequentiallyConsistent) == 5, "\(measured) pictures came.")
                try check(most.load(ordering: .sequentiallyConsistent) == 1, "\(most.load(ordering: .sequentiallyConsistent)) were decoded at once.")
            }
        },
    ]
}
