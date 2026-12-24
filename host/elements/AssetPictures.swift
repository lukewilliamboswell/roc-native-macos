// The pictures of an app's assets, decoded away from the main thread at about
// the size that they are shown (docs/architecture.adoc, "Pictures of assets").

import AppKit
import HostCore
import HostObserve
import ImageIO
import Synchronization

/// What a picture's file says of itself without its pixels.
struct PictureFile: Sendable {
    let path: String
    /// Its natural size, in points.
    let size: CGSize
    let wide: Int, high: Int

    init(path: String, size: CGSize, wide: Int, high: Int) {
        (self.path, self.size, self.wide, self.high) = (path, size, wide, high)
    }

    /// Reads the header alone, however large the file is. AppKit reads a file
    /// whole. Nil for a file without pixels, such as a PDF.
    ///
    /// The answer is AppKit's: the first picture's size at its resolution, and
    /// the pixels of the largest.
    init?(header path: String) {
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else { return nil }
        var size = CGSize.zero, wide = 0, high = 0
        // Counting the frames of an animation can take its whole file, and all
        // have one size. Only these types hold a picture at several sizes.
        let type = CGImageSourceGetType(source) as String?
        let count = ["com.apple.icns", "com.microsoft.ico", "public.tiff"].contains(type) ? CGImageSourceGetCount(source) : 1
        for index in 0..<count {
            let properties: AnyObject? = CGImageSourceCopyPropertiesAtIndex(source, index, nil)
            guard let words = properties as? [String: Any] else { continue }
            func number(_ key: CFString) -> Double { (words[key as String] as? NSNumber)?.doubleValue ?? 0 }
            let across = number(kCGImagePropertyPixelWidth), down = number(kCGImagePropertyPixelHeight)
            guard across > 0, down > 0 else { continue }
            // From 5 on, the picture is stored on its side.
            let turned = number(kCGImagePropertyOrientation) >= 5
            if size == .zero {
                func points(_ pixels: Double, _ resolution: Double) -> Double { resolution > 0 ? pixels * 72 / resolution : pixels }
                let width = points(across, number(kCGImagePropertyDPIWidth)), height = points(down, number(kCGImagePropertyDPIHeight))
                size = turned ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
            }
            if Int(turned ? down : across) > wide { (wide, high) = turned ? (Int(down), Int(across)) : (Int(across), Int(down)) }
        }
        guard wide > 0 else { return nil }
        self.init(path: path, size: size, wide: wide, high: high)
    }

    /// How often both sides can be halved and still cover `wide` × `high`.
    func halvings(toCover wide: CGFloat, _ high: CGFloat) -> Int {
        var count = 0
        while CGFloat(self.wide >> (count + 1)) >= max(wide, 1), CGFloat(self.high >> (count + 1)) >= max(high, 1) { count += 1 }
        return count
    }
}

enum PictureDecoder {
    enum Outcome: Sendable {
        case decoded(CGImage, bytes: Int), unreadable
        /// It is gone, or another picture than the one that was laid out.
        case changed
    }

    /// Read the file once and draw it into pixels of its own. AppKit allows an image that one
    /// thread makes and draws to be passed to another as pixels.
    static func decode(_ file: PictureFile, halvings: Int) -> Outcome {
        autoreleasepool {
            // AppKit could count the pixels of some type in another way, so
            // the header is compared with the header.
            guard let now = PictureFile(header: file.path) else { return bytes(of: file) == 0 ? .changed : .unreadable }
            guard now.wide == file.wide, now.high == file.high else { return .changed }
            guard let image = NSImage(contentsOfFile: file.path), image.isValid else { return .unreadable }
            let own = largest(of: image)?.colorSpace
            let space = own?.colorSpaceModel == .rgb ? own?.cgColorSpace : nil
            let wide = max(file.wide >> halvings, 1), high = max(file.high >> halvings, 1)
            guard let context = canvas(wide, high, in: space) else { return .unreadable }
            context.interpolationQuality = .high
            let before = NSGraphicsContext.current
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            image.draw(in: NSRect(x: 0, y: 0, width: wide, height: high), from: .zero, operation: .copy, fraction: 1)
            NSGraphicsContext.current = before
            return context.makeImage().map { .decoded($0, bytes: wide * high * 4) } ?? .unreadable
        }
    }

    /// The length of the file, or 0 if it is gone.
    static func bytes(of file: PictureFile) -> Int64 {
        var info = stat()
        return stat(file.path, &info) == 0 ? Int64(info.st_size) : 0
    }

    /// Pixels to draw into, in `space` or else in sRGB. Not every colour space
    /// that a file can have can be drawn into.
    static func canvas(_ wide: Int, _ high: Int, in space: CGColorSpace?) -> CGContext? {
        for space in [space, CGColorSpace(name: CGColorSpace.sRGB)] {
            guard let space else { continue }
            if let context = CGContext(data: nil, width: wide, height: high, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                       bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) { return context }
        }
        return nil
    }

    /// A file such as an icon can hold a picture at several sizes.
    static func largest(of image: NSImage) -> NSBitmapImageRep? {
        var largest: NSBitmapImageRep?
        for case let bitmap as NSBitmapImageRep in image.representations where bitmap.pixelsWide > largest?.pixelsWide ?? 0 { largest = bitmap }
        return largest
    }
}

/// A picture ready to draw. Who shows it keeps it.
@MainActor
final class DecodedPicture {
    let image: NSImage
    let size: CGSize
    let bytes: Int

    init(_ pixels: CGImage, bytes: Int, size: CGSize) {
        image = NSImage(cgImage: pixels, size: size)
        self.size = size
        self.bytes = bytes
    }
}

/// What shows a picture, and gets it once it is decoded.
@MainActor
protocol PictureWaiting: AnyObject {
    func take(_ key: AssetPictures.Key, _ picture: DecodedPicture)
    func fail(_ key: AssetPictures.Key)
    /// Another size of its picture is there, for one that has none.
    func pictureChanged()
}

/// Reads each file's size once, and each picture once at each size.
@MainActor
final class AssetPictures {
    enum Source {
        case pixels(PictureFile)
        /// It has no pixels, so it is drawn as it is.
        case vector(NSImage)
        /// The app no longer has its assets (`Assets.hasGone`). Nothing is drawn.
        case gone

        var size: CGSize {
            switch self {
            case .pixels(let file): file.size
            case .vector(let image): image.size
            case .gone: .zero
            }
        }
    }

    struct Key: Hashable {
        let name: String
        let halvings: Int
    }

    private final class Request: Sendable {
        let cancelled = Atomic(false)
    }

    private struct WeakPicture { weak var value: DecodedPicture? }
    private struct WeakView { weak var value: (any PictureWaiting)? }

    static let shared = AssetPictures()
    nonisolated static let queue = DispatchQueue(label: "roc-native-macos.pictures", qos: .userInitiated)

    /// A picture that fills a 5K display takes 59 MB. So the last one stays
    /// when its view goes, and small ones stay by the hundred.
    static let budget = 64 << 20

    private let budget: Int
    private let locate: @MainActor (String) -> String?
    private let decode: @Sendable (PictureFile, Int) -> PictureDecoder.Outcome
    private var sources: [String: Source] = [:]
    /// Every picture that a view shows or that is kept.
    private var known: [Key: WeakPicture] = [:]
    private var tidyAt = 64
    /// The last used, whether a view shows them or not.
    private var kept: [Key: (picture: DecodedPicture, used: UInt64)] = [:]
    private var uses: UInt64 = 0
    /// The files that a picture was made of. When another size of one can't be
    /// made, as when memory is short, that is no mistake of the app.
    private var made: Set<String> = []
    private var failed: Set<Key> = []
    /// The views that such a failure left without the picture that they want.
    private var without: [String: [ObjectIdentifier: WeakView]] = [:]
    private(set) var keptBytes = 0
    private var requests: [Key: (request: Request, waiting: [ObjectIdentifier: WeakView])] = [:]
    private var settling: [CheckedContinuation<Void, Never>] = []

    init(budget: Int = AssetPictures.budget, locate: @escaping @MainActor (String) -> String? = Assets.path,
         decode: @escaping @Sendable (PictureFile, Int) -> PictureDecoder.Outcome = PictureDecoder.decode) {
        self.budget = budget
        self.locate = locate
        self.decode = decode
    }

    /// The file's size, for the first layout. The app ships the file, so one that
    /// is missing or no image is a mistake of the app, while the app has its assets.
    func source(_ name: String) -> Source {
        if let source = sources[name] { return source }
        guard let path = locate(name) else { return .gone }
        let source: Source
        if let file = PictureFile(header: path) {
            source = .pixels(file)
        } else {
            guard let image = NSImage(contentsOfFile: path), image.isValid, image.size.width > 0, image.size.height > 0 else {
                if Assets.hasGone() { return .gone }
                Assets.unreadable(name, path)
            }
            source = .vector(image)
        }
        sources[name] = source
        return source
    }

    /// The picture at this size, if it is decoded.
    func find(_ key: Key) -> DecodedPicture? {
        guard let picture = known[key]?.value else { return nil }
        keep(key, picture)
        return picture
    }

    /// The next larger one, to draw until the right one is there. If that
    /// can't be made, any other will do.
    func larger(than key: Key) -> DecodedPicture? {
        for halvings in stride(from: key.halvings - 1, through: 0, by: -1) {
            if let picture = known[Key(name: key.name, halvings: halvings)]?.value { return picture }
        }
        return failed.contains(key) ? other(of: key.name) : nil
    }

    private func other(of name: String) -> DecodedPicture? {
        known.lazy.filter { $0.key.name == name }.compactMap(\.value.value).max { $0.bytes < $1.bytes }
    }

    /// Decode the picture and then draw `view` again. True if this began it.
    func request(_ key: Key, _ file: PictureFile, for view: any PictureWaiting) -> Bool {
        // Try once more only for a view that has nothing to draw.
        if failed.contains(key), other(of: key.name) != nil { return false }
        let began = requests[key] == nil
        requests[key, default: (Request(), [:])].waiting[ObjectIdentifier(view)] = WeakView(value: view)
        guard began, let request = requests[key]?.request else { return false }
        let decode = decode, recording = Observe.current
        Self.queue.async {
            guard !request.cancelled.load(ordering: .relaxed) else { return }
            let start = recording?.now()
            let outcome = decode(file, key.halvings)
            if let start { recording?.record(.pictureDecode, from: start, bytes: PictureDecoder.bytes(of: file)) }
            MainActorHop.post { [weak self] in self?.ended(key, request, file, outcome) }
        }
        return true
    }

    /// `view` has gone or wants another picture. A decode that nobody waits
    /// for is given up.
    func withdraw(_ key: Key, _ view: any PictureWaiting) {
        without[key.name]?[ObjectIdentifier(view)] = nil
        guard let entry = requests[key] else { return }
        requests[key]?.waiting[ObjectIdentifier(view)] = nil
        guard requests[key]?.waiting.isEmpty == true else { return }
        entry.request.cancelled.store(true, ordering: .relaxed)
        requests[key] = nil
        settle()
    }

    private func ended(_ key: Key, _ request: Request, _ file: PictureFile, _ outcome: PictureDecoder.Outcome) {
        guard let entry = requests[key], entry.request === request else { return }
        requests[key] = nil
        defer { settle() }
        switch outcome {
        case .decoded(let pixels, let bytes):
            let picture = DecodedPicture(pixels, bytes: bytes, size: file.size)
            made.insert(key.name)
            failed.remove(key)
            known[key] = WeakPicture(value: picture)
            // The views take it before the limit can. One that wants another
            // picture by now no longer waits here.
            for view in entry.waiting.values { view.value?.take(key, picture) }
            for view in (without.removeValue(forKey: key.name) ?? [:]).values { view.value?.pictureChanged() }
            keep(key, picture)
        case .unreadable:
            guard made.contains(key.name) else { Assets.unreadable(key.name, file.path) }
            fail(key, "could not be decoded at another size", entry.waiting)
        case .changed:
            fail(key, "is gone or has changed since the app first read it", entry.waiting)
        }
    }

    /// The views keep what they have. An app ends only for a file that never
    /// was a picture.
    private func fail(_ key: Key, _ why: String, _ views: [ObjectIdentifier: WeakView]) {
        for (id, view) in views {
            without[key.name, default: [:]][id] = view
            view.value?.fail(key)
        }
        guard failed.insert(key).inserted else { return }
        fputs("roc-native-macos: asset \"\(key.name)\" \(why), so what is shown stays\n", __stderrp)
    }

    /// Keep `picture`, and let go of those that were not used for longest once
    /// all take too much. One that a view shows stays with that view.
    private func keep(_ key: Key, _ picture: DecodedPicture) {
        uses += 1
        if kept.updateValue((picture, uses), forKey: key) == nil { keptBytes += picture.bytes }
        if keptBytes > budget {
            // Down to half, so the next pictures don't sort them all again.
            // The one just used stays, however large it is.
            for (key, entry) in kept.sorted(by: { $0.value.used < $1.value.used }) where keptBytes > budget / 2 && entry.used != uses {
                keptBytes -= entry.picture.bytes
                kept[key] = nil
            }
        }
        if known.count >= tidyAt {
            known = known.filter { $0.value.value != nil }
            tidyAt = max(64, known.count * 2)
        }
    }

    // MARK: Specs

    /// Whether every picture that a view asked for is there. A spec's next
    /// step waits for it, as it does for shaders.
    var isSettled: Bool { requests.isEmpty }

    func settled() async {
        guard !isSettled else { return }
        await withCheckedContinuation { settling.append($0) }
    }

    private func settle() {
        guard isSettled else { return }
        let waiting = settling
        settling = []
        for continuation in waiting { continuation.resume() }
    }
}
