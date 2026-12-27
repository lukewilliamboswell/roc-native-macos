import AppKit
import HostCore
import ImageIO

/// A picture on the clipboard. It is taken when the person pastes, because another copy can replace
/// it, and becomes a file off the main thread.
struct PastedPicture: Sendable {
    enum Form {
        case png, jpeg, tiff

        var type: NSPasteboard.PasteboardType {
            switch self {
            case .png: .png
            case .jpeg: PastedPicture.jpeg
            case .tiff: PastedPicture.tiff
            }
        }
    }

    struct Limits {
        /// Of the finished file, as for a picture that the app copies.
        var bytes = PasteboardService.maxPicture
        /// Of a TIFF, which is decoded. A screen of 8K has 33 million.
        var pixels = 64 << 20
        /// Of what one paste asks for, and so of a TIFF. The bytes wait in memory, and nothing says how
        /// many an item has before it is read.
        var asked = 256 << 20
    }

    /// https://developer.apple.com/documentation/uniformtypeidentifiers/uttype-swift.struct/jpeg
    static let jpeg = NSPasteboard.PasteboardType("public.jpeg")
    /// https://developer.apple.com/documentation/uniformtypeidentifiers/uttype-swift.struct/tiff
    static let tiff = NSPasteboard.PasteboardType("public.tiff")
    /// How the files begin (https://www.w3.org/TR/png-3/#3PNGsignature, ITU-T T.81, B.1.1.3).
    private static let png: [UInt8] = [137, 80, 78, 71, 13, 10, 26, 10], startOfImage: [UInt8] = [0xFF, 0xD8, 0xFF]

    let form: Form
    let bytes: Data

    /// The form to take of an item, or nil when it has no picture. The types are in the order of the app
    /// that copied it, and a TIFF is only for an item that has nothing else. An item with the address of a file is that
    /// file, and its picture can be an icon. Looks at no bytes.
    static func form(of item: NSPasteboardItem) -> Form? {
        let types = item.types
        guard !types.contains(.fileURL) else { return nil }
        for type in types {
            if type == .png { return .png }
            if type == jpeg { return .jpeg }
        }
        return types.contains(tiff) ? .tiff : nil
    }

    /// Whether it is worth keeping until its turn. A TIFF shrinks as a PNG.
    func fits(_ limits: Limits) -> Bool { bytes.count <= (form == .tiff ? limits.asked : limits.bytes) }

    /// The picture as a file that goes with its last handle. Nil for what is over a limit
    /// or no picture. Blocks.
    func open(_ limits: Limits = Limits(), for job: FileJob) -> FileEntry? {
        guard let file = form == .tiff ? job.compute({ converted(limits) }) : written(limits) else { return nil }
        let entry = form == .jpeg ? FileEntry.open(file, name: "Pasted picture.jpg", mime: "image/jpeg")
            : FileEntry.open(file, name: "Pasted picture.png", mime: "image/png")
        guard let entry, entry.size <= UInt64(limits.bytes) else { return nil }
        return entry
    }

    private func written(_ limits: Limits) -> TempFile? {
        guard bytes.count <= limits.bytes, bytes.starts(with: form == .png ? Self.png : Self.startOfImage),
              let (file, stream) = try? TempFile.create() else { return nil }
        let out = stream.assumingMemoryBound(to: FILE.self)
        let isWhole = bytes.withUnsafeBytes { fwrite($0.baseAddress, 1, $0.count, out) == $0.count }
        // The disk can be full only when it closes.
        return fclose(out) == 0 && isWhole ? file : nil
    }

    /// As a PNG, which has the pixels, the colours and the resolution of the TIFF.
    private func converted(_ limits: Limits) -> TempFile? {
        autoreleasepool {
            guard let source = CGImageSourceCreateWithData(bytes as CFData, nil), let index = Self.largest(in: source, limits.pixels),
                  let picture = CGImageSourceCreateImageAtIndex(source, index, nil), let (file, stream) = try? TempFile.create() else { return nil }
            fclose(stream.assumingMemoryBound(to: FILE.self))
            guard let out = CGImageDestinationCreateWithURL(URL(fileURLWithPath: file.path) as CFURL, "public.png" as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(out, picture, CGImageSourceCopyPropertiesAtIndex(source, index, nil))
            return CGImageDestinationFinalize(out) ? file : nil
        }
    }

    /// An app can copy one picture at several sizes. The headers say how large each is.
    private static func largest(in source: CGImageSource, _ most: Int) -> Int? {
        var best: (index: Int, pixels: Double)?
        for index in 0..<CGImageSourceGetCount(source) {
            let properties: AnyObject? = CGImageSourceCopyPropertiesAtIndex(source, index, nil)
            guard let words = properties as? [String: Any] else { continue }
            func number(_ key: CFString) -> Double { (words[key as String] as? NSNumber)?.doubleValue ?? 0 }
            let pixels = number(kCGImagePropertyPixelWidth) * number(kCGImagePropertyPixelHeight)
            if pixels > best?.pixels ?? 0 { best = (index, pixels) }
        }
        guard let best, best.pixels <= Double(most) else { return nil }
        return best.index
    }
}

/// One thing of a paste.
enum PastedThing: Sendable {
    case file(GivenFile), picture(PastedPicture)
    /// Something that is no file, or that has gone.
    case gone
}

extension Pasteboard {
    /// Whether an item has a picture. macOS also says so of the whole pasteboard for forms that it would make
    /// itself, so this asks the items.
    var hasPictures: Bool {
        guard let types, [.png, PastedPicture.jpeg, PastedPicture.tiff].contains(where: types.contains) else { return false }
        return pasteboardItems?.contains { PastedPicture.form(of: $0) != nil } == true
    }

    /// Whether it has a plain text.
    var hasText: Bool { types?.contains(.string) == true }
}
