// The picture of a file that a person gave the app. Unlike an asset, it can be anything, of
// any size and on any volume, so nothing of it is read on the main thread and a failure is a
// value for the app.
import AppKit
import HostCore
import ImageIO

/// Why a file is not shown. `Ui.PictureFailure` reads the words.
enum PictureRefusal: String, Sendable {
    case notAPicture = "not-a-picture"
    case tooLarge = "too-large"
    case unreadable
}

enum FilePictures {
    /// The most pixels that are decoded, which can all be in memory for that long.
    static let maxPixels = 1 << 28
    /// The most bytes that are read, as for a paste. ImageIO needs all of a file, also for its size alone.
    static let maxBytes = PastedPicture.Limits().asked
    /// Enough of a file for ImageIO to know its kind.
    static let head = 4096
    static let piece = 1 << 20

    enum Read: Sendable {
        case bytes(Data), refused(PictureRefusal)
        /// Another picture took the turn of this one.
        case passed
    }

    /// Read `range` into memory. A file over the limit isn't read at all, and of one that is no
    /// picture, such as a film, only the head is. `holdsPlace` is asked before each piece, because
    /// reads that stood still can all wake at once, and only one may take a whole file into memory.
    @Sendable
    static func read(_ range: FileRange, _ job: FileJob, _ holdsPlace: () -> Bool) -> Read { read(range, job, limit: maxBytes, holdsPlace) }

    static func read(_ range: FileRange, _ job: FileJob, limit: Int = maxBytes, _ holdsPlace: () -> Bool = { true }) -> Read {
        guard range.length <= UInt64(limit) else { return .refused(.tooLarge) }
        let count = Int(range.length), first = min(count, head)
        var bytes = Data(count: count)
        func fill(_ part: Range<Int>) -> Bool {
            bytes.withUnsafeMutableBytes {
                range.entry.fill(UnsafeMutableRawBufferPointer(rebasing: $0[part]), from: range.start + UInt64(part.lowerBound), for: job)
            }
        }
        guard fill(0..<first) else { return .refused(.unreadable) }
        guard count > 0, isPicture(bytes, first) else { return .refused(.notAPicture) }
        for start in stride(from: first, to: count, by: piece) {
            guard holdsPlace() else { return .passed }
            guard fill(start..<min(start + piece, count)) else { return .refused(.unreadable) }
        }
        return .bytes(bytes)
    }

    /// ImageIO would make a picture of a PDF's first page.
    private static func isPicture(_ bytes: Data, _ count: Int) -> Bool {
        let head = bytes.withUnsafeBytes { NSData(bytes: $0.baseAddress, length: count) }
        guard let source = CGImageSourceCreateWithData(head, nil), let type = CGImageSourceGetType(source) as String? else { return false }
        return type != "com.adobe.pdf"
    }

    /// Without `file`, the size of the picture in `bytes`, and with it, the picture. It is upright,
    /// and ImageIO makes it small as it decodes where the format allows.
    @Sendable
    static func decode(_ bytes: Data, _ range: FileRange, _ file: PictureFile?, _ halvings: Int) -> PictureDecoder.Outcome {
        decode(bytes, range, file, halvings, limit: maxPixels)
    }

    static func decode(_ bytes: Data, _ range: FileRange, _ file: PictureFile?, _ halvings: Int, limit: Int) -> PictureDecoder.Outcome {
        autoreleasepool {
            guard let source = CGImageSourceCreateWithData(bytes as CFData, nil), let now = PictureFile(header: source, range: range) else { return .refused(.notAPicture) }
            guard now.wide <= limit / now.high else { return .refused(.tooLarge) }
            guard let file else { return .measured(now) }
            let options: [String: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways as String: true,
                kCGImageSourceCreateThumbnailWithTransform as String: true,
                kCGImageSourceThumbnailMaxPixelSize as String: max(max(file.wide, file.high) >> halvings, 1),
            ]
            guard let made = CGImageSourceCreateThumbnailAtIndex(source, file.index, options as CFDictionary) else { return .refused(.notAPicture) }
            let space = made.colorSpace.flatMap { $0.model == .rgb ? $0 : nil }
            return PictureDecoder.draw(NSImage(cgImage: made, size: .zero), at: file, halvings, in: space) ?? .refused(.notAPicture)
        }
    }
}
