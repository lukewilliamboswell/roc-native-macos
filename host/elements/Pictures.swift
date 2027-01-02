// The pictures of an app's assets and of a person's files, decoded away from the main
// thread at about the size that they are shown (docs/architecture.adoc, "Pictures of assets and files").

import AppKit
import HostCore
import HostObserve
import ImageIO
import Synchronization

/// Where a picture comes from. What is decoded is kept under this.
enum PictureOrigin: Hashable, Sendable {
    case asset(String)
    /// One version of a file, so a file that has changed is another picture.
    case file(FileRange.Version)
}

/// What a picture's file says of itself without its pixels.
struct PictureFile: Sendable {
    /// Of an asset.
    let path: String
    /// Of a file that a person gave the app.
    let range: FileRange?
    /// Its natural size, in points.
    let size: CGSize
    let wide: Int, high: Int
    /// The place of the largest picture, in a file with several.
    let index: Int

    init(path: String = "", range: FileRange? = nil, size: CGSize, wide: Int, high: Int, index: Int = 0) {
        (self.path, self.range, self.size, self.wide, self.high, self.index) = (path, range, size, wide, high, index)
    }

    /// The same picture for another handle of its file.
    func at(_ range: FileRange) -> PictureFile { PictureFile(range: range, size: size, wide: wide, high: high, index: index) }

    /// Reads the header alone, however large the file is. AppKit reads a file
    /// whole. Nil for a file without pixels, such as a PDF.
    ///
    /// The answer is AppKit's: the first picture's size at its resolution, and
    /// the pixels of the largest.
    init?(header path: String) {
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else { return nil }
        self.init(header: source, path: path)
    }

    init?(header source: CGImageSource, path: String = "", range: FileRange? = nil) {
        var size = CGSize.zero, wide = 0, high = 0, largest = 0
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
                let natural = Self.points(across, down, at: number(kCGImagePropertyDPIWidth), number(kCGImagePropertyDPIHeight))
                size = turned ? CGSize(width: natural.height, height: natural.width) : natural
            }
            if Int(turned ? down : across) > wide {
                (wide, high) = turned ? (Int(down), Int(across)) : (Int(across), Int(down))
                largest = index
            }
        }
        guard wide > 0 else { return nil }
        self.init(path: path, range: range, size: size, wide: wide, high: high, index: largest)
    }

    /// The size at the file's resolution, as AppKit has it. A file can say anything, so a resolution that
    /// gives a side no picture has doesn't count, and each pixel is a point then.
    static func points(_ wide: Double, _ high: Double, at across: Double, _ down: Double) -> CGSize {
        // A line of one pixel at a high resolution is thinner than a point.
        let sides = 1 / 16...Double(longest)
        let width = across > 0 ? wide * 72 / across : wide, height = down > 0 ? high * 72 / down : high
        if sides.contains(width), sides.contains(height) { return CGSize(width: width, height: height) }
        let factor = min(1, Double(longest) / max(wide, high))
        return CGSize(width: max(1, wide * factor), height: max(1, high * factor))
    }

    /// The longest side of a picture that is made, and the longest natural size. A view draws it larger if it has to.
    static let longest = 8192

    /// How often both sides can be halved and still cover `wide` × `high`, or more often if the
    /// picture would be longer than `longest`.
    func halvings(toCover wide: CGFloat, _ high: CGFloat) -> Int {
        var count = 0
        while max(self.wide, self.high) >> count > Self.longest { count += 1 }
        while CGFloat(self.wide >> (count + 1)) >= max(wide, 1), CGFloat(self.high >> (count + 1)) >= max(high, 1) { count += 1 }
        return count
    }
}

enum PictureDecoder {
    enum Outcome: Sendable {
        case decoded(CGImage, bytes: Int), unreadable
        /// It is gone, or another picture than the one that was laid out.
        case changed
        /// The size of a file's picture, before its pixels.
        case measured(PictureFile)
        /// Only a person's file. The app hears of it.
        case refused(PictureRefusal)
        /// The read of a person's file stood still for so long that another picture took its turn.
        case passed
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
            return draw(image, at: file, halvings, in: own?.colorSpaceModel == .rgb ? own?.cgColorSpace : nil) ?? .unreadable
        }
    }

    /// Draw `image` into pixels of its own, so that nothing is left to decode.
    static func draw(_ image: NSImage, at file: PictureFile, _ halvings: Int, in space: CGColorSpace?) -> Outcome? {
        let wide = max(file.wide >> halvings, 1), high = max(file.high >> halvings, 1)
        guard let context = canvas(wide, high, in: space) else { return nil }
        context.interpolationQuality = .high
        let before = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        image.draw(in: NSRect(x: 0, y: 0, width: wide, height: high), from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.current = before
        return context.makeImage().map { .decoded($0, bytes: wide * high * 4) }
    }

    /// The length of the file, or 0 if it is gone.
    static func bytes(of file: PictureFile) -> Int64 {
        if let range = file.range { return Int64(range.length) }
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
    let bytes: Int
    /// The size of the whole picture. It keeps no file open.
    let file: PictureFile
    var size: CGSize { file.size }

    init(_ pixels: CGImage, bytes: Int, of file: PictureFile) {
        image = NSImage(cgImage: pixels, size: file.size)
        self.bytes = bytes
        self.file = PictureFile(path: file.path, size: file.size, wide: file.wide, high: file.high, index: file.index)
    }
}

/// What shows a picture, and gets it once it is decoded.
@MainActor
protocol PictureWaiting: AnyObject {
    func take(_ key: Pictures.Key, _ picture: DecodedPicture)
    func fail(_ key: Pictures.Key)
    /// Another size of its picture is there, for one that has none.
    func pictureChanged()
    /// The size of its file's picture is known now.
    func measured(_ file: PictureFile)
    /// Its file gives no picture, or not at this size.
    func refuse(_ key: Pictures.Key, _ why: PictureRefusal)
}

/// Only a view of a file asks for a size first, and hears why there is none.
extension PictureWaiting {
    func measured(_ file: PictureFile) {}
    func refuse(_ key: Pictures.Key, _ why: PictureRefusal) {}
}

/// Reads each asset's size once, and each picture once at each size.
@MainActor
final class Pictures {
    enum Source {
        case pixels(PictureFile)
        /// It has no pixels, so it is drawn as it is.
        case vector(NSImage)
        /// The app no longer has its assets (`Assets.hasGone`). Nothing is drawn.
        case gone
        /// A person's file whose size is not read yet, or that gives no picture.
        case waiting(FileRange), refused

        var size: CGSize {
            switch self {
            case .pixels(let file): file.size
            case .vector(let image): image.size
            case .gone, .waiting, .refused: .zero
            }
        }
    }

    struct Key: Hashable {
        let origin: PictureOrigin
        /// Nil for the size alone.
        let halvings: Int?

        init(_ origin: PictureOrigin, _ halvings: Int?) { (self.origin, self.halvings) = (origin, halvings) }
        init(name: String, halvings: Int) { self.init(.asset(name), halvings) }
    }

    private struct WeakPicture { weak var value: DecodedPicture? }
    private struct WeakView { weak var value: (any PictureWaiting)? }

    static let shared = Pictures()
    nonisolated static let queue = DispatchQueue(label: "roc-native-macos.pictures", qos: .userInitiated)

    /// A picture that fills a 5K display takes 59 MB. So the last one stays
    /// when its view goes, and small ones stay by the hundred.
    static let budget = 64 << 20

    private let budget: Int
    private let locate: @MainActor (String) -> String?
    private let decode: @Sendable (PictureFile, Int) -> PictureDecoder.Outcome
    /// The files of people can be on a volume that has gone. So they have a queue of their own,
    /// where a read that stands still holds nobody up. One is decoded at a time, because a large
    /// one can take all of its bytes and pixels in memory for that long.
    private let files: FileJobs
    private let readFile: @Sendable (FileRange, FileJob, () -> Bool) -> FilePictures.Read
    private let decodeFile: @Sendable (Data, FileRange, PictureFile?, Int) -> PictureDecoder.Outcome
    private var sources: [String: Source] = [:]
    /// Every picture that a view shows or that is kept.
    private var known: [Key: WeakPicture] = [:]
    /// The last one made of each origin, which knows the size of the whole.
    private var latest: [PictureOrigin: WeakPicture] = [:]
    private var tidyAt = 64
    /// The last used, whether a view shows them or not.
    private var kept: [Key: (picture: DecodedPicture, used: UInt64)] = [:]
    private var uses: UInt64 = 0
    /// The files that a picture was made of. When another size of one can't be
    /// made, as when memory is short, that is no mistake of the app.
    private var made: Set<PictureOrigin> = []
    private var failed: Set<Key> = []
    /// The views that such a failure left without the picture that they want.
    private var without: [PictureOrigin: [ObjectIdentifier: WeakView]] = [:]
    private(set) var keptBytes = 0
    private var requests: [Key: (request: FileJob, waiting: [ObjectIdentifier: WeakView])] = [:]
    private var settling: [CheckedContinuation<Void, Never>] = []

    init(budget: Int = Pictures.budget, locate: @escaping @MainActor (String) -> String? = Assets.path,
         decode: @escaping @Sendable (PictureFile, Int) -> PictureDecoder.Outcome = PictureDecoder.decode,
         files: FileJobs = FileJobs(on: DispatchQueue(label: "roc-native-macos.picture-files", qos: .userInitiated, attributes: .concurrent), places: 1),
         readFile: @escaping @Sendable (FileRange, FileJob, () -> Bool) -> FilePictures.Read = FilePictures.read,
         decodeFile: @escaping @Sendable (Data, FileRange, PictureFile?, Int) -> PictureDecoder.Outcome = FilePictures.decode) {
        self.budget = budget
        self.locate = locate
        self.decode = decode
        self.files = files
        self.readFile = readFile
        self.decodeFile = decodeFile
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

    /// The size of a file's picture, if one of it is there.
    func size(of range: FileRange) -> PictureFile? { latest[.file(range.version)]?.value?.file.at(range) }

    /// The picture at this size, if it is decoded.
    func find(_ key: Key) -> DecodedPicture? {
        guard let picture = known[key]?.value else { return nil }
        keep(key, picture)
        return picture
    }

    /// The next larger one, to draw until the right one is there. If that
    /// can't be made, any other will do.
    func larger(than key: Key) -> DecodedPicture? {
        for halvings in stride(from: (key.halvings ?? 0) - 1, through: 0, by: -1) {
            if let picture = known[Key(key.origin, halvings)]?.value { return picture }
        }
        return failed.contains(key) ? other(of: key.origin) : nil
    }

    private func other(of origin: PictureOrigin) -> DecodedPicture? {
        known.lazy.filter { $0.key.origin == origin }.compactMap(\.value.value).max { $0.bytes < $1.bytes }
    }

    /// Decode the picture and then draw `view` again. True if this began it.
    func request(_ key: Key, _ file: PictureFile, for view: any PictureWaiting) -> Bool {
        // Try once more only for a view that has nothing to draw.
        if failed.contains(key), other(of: key.origin) != nil { return false }
        guard let request = wait(key, view) else { return false }
        if let range = file.range {
            begin(key, request, file, in: range)
        } else {
            Self.queue.async(execute: work(key, request, file) { [decode] in decode(file, key.halvings ?? 0) })
        }
        return true
    }

    /// Read the size of a file's picture, for a view that has none of it.
    func measure(_ range: FileRange, for view: any PictureWaiting) {
        let key = Key(.file(range.version), nil)
        guard let request = wait(key, view) else { return }
        begin(key, request, nil, in: range)
    }

    /// The new request that `view` waits for, or nil when one is under way.
    private func wait(_ key: Key, _ view: any PictureWaiting) -> FileJob? {
        let began = requests[key] == nil
        requests[key, default: (FileJob(), [:])].waiting[ObjectIdentifier(view)] = WeakView(value: view)
        return began ? requests[key]?.request : nil
    }

    /// Read a person's file and then decode it from memory. The job keeps its place while it decodes, so
    /// there is never more than one file whose bytes wait or are decoded. A job that lost its place
    /// drops the bytes instead and takes its turn again. By then macOS often has the file in its cache.
    private func begin(_ key: Key, _ request: FileJob, _ file: PictureFile?, in range: FileRange) {
        let run = work(key, request, file, in: range) { [files, readFile, decodeFile] in
            switch readFile(range, request, { files.holdsPlace(request) }) {
            case .passed: .passed
            case .refused(let why): .refused(why)
            case .bytes(let bytes): request.compute { files.holdsPlace(request) ? decodeFile(bytes, range, file, key.halvings ?? 0) : .passed }
            }
        }
        files.add(request) { _ in run() }
    }

    /// `make` with its time in the recording, and its outcome sent to the main thread.
    private func work(_ key: Key, _ request: FileJob, _ file: PictureFile?, in range: FileRange? = nil,
                      _ make: @escaping @Sendable () -> PictureDecoder.Outcome) -> @Sendable () -> Void {
        let recording = Observe.current
        return { [self] in
            guard !request.isCancelled else { return }
            let start = recording?.now()
            let outcome = make()
            if case .passed = outcome {} else if let start, let file { recording?.record(.pictureDecode, from: start, arg: PictureDecoder.bytes(of: file)) }
            MainActorHop.post { [weak self] in self?.ended(key, request, file, range, outcome) }
        }
    }

    /// `view` has gone or wants another picture. A decode that nobody waits
    /// for is given up.
    func withdraw(_ key: Key, _ view: any PictureWaiting) {
        without[key.origin]?[ObjectIdentifier(view)] = nil
        guard let entry = requests[key] else { return }
        requests[key]?.waiting[ObjectIdentifier(view)] = nil
        guard requests[key]?.waiting.isEmpty == true else { return }
        _ = files.cancel(entry.request)
        requests[key] = nil
        settle()
    }

    private func ended(_ key: Key, _ request: FileJob, _ file: PictureFile?, _ range: FileRange?, _ outcome: PictureDecoder.Outcome) {
        guard let entry = requests[key], entry.request === request else { return }
        requests[key] = nil
        defer { settle() }
        switch outcome {
        case .decoded(let pixels, let bytes):
            guard let file else { fatal("a picture was decoded before its size was known") }
            let picture = DecodedPicture(pixels, bytes: bytes, of: file)
            if case .asset = key.origin { made.insert(key.origin) }
            failed.remove(key)
            known[key] = WeakPicture(value: picture)
            latest[key.origin] = WeakPicture(value: picture)
            // The views take it before the limit can. One that wants another
            // picture by now no longer waits here.
            for view in entry.waiting.values { view.value?.take(key, picture) }
            for view in (without.removeValue(forKey: key.origin) ?? [:]).values { view.value?.pictureChanged() }
            keep(key, picture)
        case .measured(let file):
            for view in entry.waiting.values { view.value?.measured(file) }
        case .refused(let why):
            for view in entry.waiting.values { view.value?.refuse(key, why) }
        case .passed:
            guard let range else { fatal("the picture of an asset lost its turn") }
            let again = FileJob()
            requests[key] = (again, entry.waiting)
            begin(key, again, file, in: range)
        case .unreadable:
            guard made.contains(key.origin) else { Assets.unreadable(name(of: key), file?.path ?? "") }
            fail(key, "could not be decoded at another size", entry.waiting)
        case .changed:
            fail(key, "is gone or has changed since the app first read it", entry.waiting)
        }
    }

    /// Only an asset has one. Nothing says the name of a person's file.
    private func name(of key: Key) -> String {
        guard case .asset(let name) = key.origin else { fatal("the picture of a file failed as an asset does") }
        return name
    }

    /// The views keep what they have. An app ends only for a file that never
    /// was a picture.
    private func fail(_ key: Key, _ why: String, _ views: [ObjectIdentifier: WeakView]) {
        for (id, view) in views {
            without[key.origin, default: [:]][id] = view
            view.value?.fail(key)
        }
        guard failed.insert(key).inserted else { return }
        fputs("roc-native-macos: asset \"\(name(of: key))\" \(why), so what is shown stays\n", __stderrp)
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
            latest = latest.filter { $0.value.value != nil }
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
