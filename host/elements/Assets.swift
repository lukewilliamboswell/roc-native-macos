// Assets: the files an app ships in its `assets/` directory, found by name.

import AppKit
import CoreText
import HostCore
import HostObserve
import Synchronization

// MARK: - Finding an asset

/// An app's assets are the files of the `assets/` directory beside its
/// `main.roc`. `macos.roc build` copies them into
/// `<name>.app/Contents/Resources/assets/`, and beside the bare program it
/// builds (`.macos/assets/`); `scripts/build.roc` leaves a repository
/// example's program beside its own. The host looks, in order, in
///
/// 1. `ROC_ASSETS`, when it is set for a program run away from its assets;
/// 2. `Contents/Resources/assets` of the `.app` the program is in;
/// 3. `assets/` beside the program;
/// 4. for a bare program, `assets/` of the current directory: `roc main.roc`
///    builds its program in Roc's cache, away from `main.roc`, and runs it
///    in the directory it was started from. A spec uses the directory
///    passed to `--spec`.
///
/// An asset is found when a view first shows it. A missing one, or a file that
/// AppKit cannot read as an image, is a fatal error naming it, unless the whole
/// folder has gone (`hasGone`). `Pictures` reads and keeps the pictures.
package enum Assets {
    /// The `assets/` folder that the app has. Read it as the app starts, because an app
    /// that is moved later no longer finds its own.
    package struct Folder: Sendable {
        /// Without links.
        package let path: String
        private let device: dev_t
        private let inode: ino_t

        package init?(_ asked: String) {
            guard let path = resolved(asked), let info = status(path), info.st_mode & 0o170000 == 0o040000 else { return nil }
            (self.path, device, inode) = (path, info.st_dev, info.st_ino)
        }

        /// False when the app was moved, replaced or deleted since.
        var isThere: Bool { status(path).map { $0.st_dev == device && $0.st_ino == inode } ?? false }
    }

    /// The directories looked in, in order.
    static let searched: [String] = {
        if let dir = Settings.current.assetsDir { return [dir] }
        let program = Bundle.main.executablePath.flatMap(resolved) ?? "."
        let dir = String(program[..<(program.lastIndex(of: "/") ?? program.endIndex)])
        let inApp = dir.hasSuffix(".app/Contents/MacOS")
        return inApp ? ["\(dir.dropLast("MacOS".count))Resources/assets", "\(dir)/assets"] : ["\(dir)/assets", "assets"]
    }()

    /// The first of `searched` that is a directory, if any.
    package static let folder: Folder? = searched.lazy.compactMap(Folder.init).first

    /// The file an asset name stands for. A name is a path inside `assets/`
    /// (`logo.png`, `icons/star.pdf`), never outside it.
    /// Nil when the folder has gone.
    static func path(_ name: String) -> String? {
        switch lookup(name) {
        case .found(let path): return path
        case .missing(let why): fatal(why)
        case .gone: return nil
        }
    }

    /// Where an asset name leads: the file, or why there is none.
    package enum Lookup {
        case found(String)
        /// A mistake in the app.
        case missing(String)
        /// Nobody's mistake (`hasGone`).
        case gone(String)
    }

    private static let saidGone = Atomic(false)

    /// Whether the app was moved, replaced or deleted since it started, so that it has no
    /// assets any more. That is no mistake in the app, and stopping could lose a person's
    /// work, so the app goes on without them. The first time, say so.
    static func hasGone(_ folder: Folder? = Assets.folder) -> Bool {
        guard let folder, !folder.isThere else { return false }
        if !saidGone.exchange(true, ordering: .relaxed) {
            let line = "The app was moved, replaced or deleted while it runs, so it no longer has its assets (\(folder.path)). New images stay empty, and new text in a packaged font has the system's."
            fputs("roc-native-macos: \(line)\n", __stderrp)
            Observe.current?.log("notice", line)
        }
        return true
    }

    package static func lookup(_ name: String, in folder: Folder? = Assets.folder) -> Lookup {
        func absent(_ why: String) -> Lookup { hasGone(folder) ? .gone(why) : .missing(why) }
        // POSIX splits paths at slash bytes, including a slash followed by a combining mark.
        let parts = name.utf8.split(separator: 0x2f, omittingEmptySubsequences: false)
        if name.utf8.contains(0) || parts.contains(where: {
            $0.isEmpty || $0.elementsEqual(".".utf8) || $0.elementsEqual("..".utf8)
        }) {
            return absent("asset \"\(name)\" is not a name inside the app's assets/ directory (such as logo.png or icons/star.pdf)")
        }
        guard let directory = folder?.path else {
            let looked = Settings.current.assetsDir.map { ["ROC_ASSETS=\($0)"] } ?? searched
            return .missing("asset \"\(name)\": the app has no assets directory (looked in \(looked.joined(separator: ", "))). Run the program from the app's directory, which holds assets/ beside src/, or set ROC_ASSETS to the app's assets directory.")
        }
        guard let path = resolved("\(directory)/\(name)"),
              path.utf8.starts(with: "\(directory == "/" ? "" : directory)/".utf8), status(path).map({ $0.st_mode & 0o170000 }) == 0o100000 else {
            return absent("asset \"\(name)\" is not in the app's assets (\(directory)). Put it in the app's assets/ directory, beside src/.")
        }
        // The folder of another version can have a file of this name.
        return hasGone(folder) ? .gone("the app was replaced") : .found(path)
    }

    /// Open an asset for `Files.asset`. It blocks, so it runs off the main thread. A name
    /// that leads to no asset stops the app, as for a view. Nil when it does.
    package static func open(_ name: String, in folder: Folder? = Assets.folder, for job: FileJob) -> StoredFiles.Answer? {
        switch lookup(name, in: folder) {
        case .gone: return .failed(.unavailable)
        case .missing(let why):
            // Only the main thread can tell the person.
            MainActorHop.post { fatal(why) }
            return nil
        case .found(let path):
            // The name that was asked for, and not the one that a link leads to.
            let last = name.utf8.split(separator: 0x2f).last.map { String(decoding: $0, as: UTF8.self) } ?? name
            switch FileEntry.open(stored: path, name: last, isAppsOwn: true) {
            case .opened(let entry):
                if hasGone(folder) { return .failed(.unavailable) }
                job.work?.count(.fileOpen)
                return .file(entry)
            case .noDescriptor: return .failed(.tooManyHandles)
            case .notAFile: return .failed(.unavailable)
            }
        }
    }

    static func unreadable(_ name: String, _ path: String) -> Never {
        fatal("asset \"\(name)\" is not an image AppKit can read (\(path))")
    }

    /// An absolute path with no symbolic links, `.` or `..`, or nil if
    /// nothing is there.
    private static func resolved(_ path: String) -> String? {
        guard let real = realpath(path, nil) else { return nil }
        defer { free(real) }
        return String(cString: real)
    }

    /// What is at `path`, if anything. The bits `0o170000` of its mode are its kind (POSIX
    /// <sys/stat.h>): `0o040000` is a directory and `0o100000` a regular file.
    private static func status(_ path: String) -> stat? {
        var info = stat()
        return stat(path, &info) == 0 ? info : nil
    }
}

// MARK: - Packaged fonts

/// The process keeps Core Text registrations and their descriptors across reloads.
@MainActor
enum PackagedFonts {
    enum Face: String, Hashable, CaseIterable {
        case regular, bold, italic, boldItalic = "bold-italic"

        init(traits: CTFontSymbolicTraits) {
            switch (traits.contains(.traitBold), traits.contains(.traitItalic)) {
            case (false, false): self = .regular
            case (true, false): self = .bold
            case (false, true): self = .italic
            case (true, true): self = .boldItalic
            }
        }
    }

    struct Failure: Error {
        let message: String
    }

    private struct FaceKey: Hashable {
        let path: String
        let family: String
        let face: Face
    }

    private struct FileFace {
        let descriptor: CTFontDescriptor
        let family: String
        let face: Face

        init(_ descriptor: CTFontDescriptor) {
            self.descriptor = descriptor
            family = CTFontDescriptorCopyAttribute(descriptor, kCTFontFamilyNameAttribute) as? String ?? ""
            let traits = CTFontDescriptorCopyAttribute(descriptor, kCTFontTraitsAttribute) as? [String: NSNumber]
            let mask = traits?[kCTFontSymbolicTrait as String]?.uint32Value ?? 0
            face = Face(traits: CTFontSymbolicTraits(rawValue: mask))
        }
    }

    private static var files: [String: [FileFace]] = [:]
    private static var selected: [FaceKey: CTFontDescriptor] = [:]
    /// By the attribute. A font that was once found needs its file's place no more.
    private static var found: [String: CTFontDescriptor] = [:]

    static func font(_ attribute: String, size: CGFloat) -> NSFont {
        let fields = attribute.components(separatedBy: "\n")
        guard fields.count == 3, let face = Face(rawValue: fields[0]),
              !fields[1].isEmpty, !fields[2].isEmpty,
              !attribute.utf8.contains(0), !attribute.utf8.contains(13) else {
            fatal("malformed packaged font attribute \(String(reflecting: attribute))")
        }
        let asset = fields[1]
        do {
            let chosen: CTFontDescriptor
            if let known = found[attribute] { chosen = known } else { chosen = try descriptor(path: assetPath(asset), family: fields[2], face: face) }
            found[attribute] = chosen
            guard let font = NSFont(descriptor: chosen as NSFontDescriptor, size: size) else {
                fatal("cannot create the \(face.rawValue) face of \"\(fields[2])\" from font asset \"\(asset)\" at \(size) points")
            }
            return font
        } catch {
            guard Assets.hasGone() else { fatal(error.message) }
            return .systemFont(ofSize: size, weight: face == .bold || face == .boldItalic ? .bold : .regular)
        }
    }

    static func assetPath(_ asset: String, in folder: Assets.Folder? = Assets.folder) throws(Failure) -> String {
        switch Assets.lookup(asset, in: folder) {
        case .found(let path):
            let ext = URL(fileURLWithPath: asset).pathExtension.lowercased()
            guard ext == "ttf" || ext == "otf" else {
                throw Failure(message: "font asset \"\(asset)\" must have a .ttf or .otf extension")
            }
            return path
        case .missing(let why), .gone(let why):
            throw Failure(message: why)
        }
    }

    static func descriptor(path: String, family: String, face: Face) throws(Failure) -> CTFontDescriptor {
        let key = FaceKey(path: path, family: family, face: face)
        if let cached = selected[key] { return cached }
        let available = try register(path: path)
        guard let matched = available.first(where: { $0.family == family && $0.face == face }) else {
            let found = available.map { "(\"\($0.family)\", \($0.face.rawValue))" }.joined(separator: ", ")
            throw Failure(message: "font asset \"\(path)\" has no \(face.rawValue) face in family \"\(family)\"; found \(found.isEmpty ? "no faces" : found)")
        }
        selected[key] = matched.descriptor
        return matched.descriptor
    }

    private static func register(path: String) throws(Failure) -> [FileFace] {
        if let cached = files[path] { return cached }
        let url = URL(fileURLWithPath: path) as CFURL
        var error: Unmanaged<CFError>?
        guard CTFontManagerRegisterFontsForURL(url, .process, &error) else {
            let reason = error.map { CFErrorCopyDescription($0.takeRetainedValue()) as String } ?? "unknown Core Text error"
            throw Failure(message: "cannot register font asset \"\(path)\": \(reason)")
        }
        let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url) as? [CTFontDescriptor] ?? []
        let available = descriptors.map(FileFace.init)
        files[path] = available
        return available
    }
}

// MARK: - The view

/// `ui-asset-image` and `ui-file-image`: an image from the app's assets, or from a file of the
/// app's, drawn in its frame.
/// Its natural size is the image's size in points. With only one side
/// bound it keeps the image's aspect ratio; `scaling` decides how it fits a
/// frame of another shape. `label` names it to VoiceOver; without one it is
/// decorative and VoiceOver skips it.
@MainActor
final class Picture: NSView, LayoutMeasuring, PictureWaiting {
    private let pictures: Pictures
    private(set) var name = ""
    private(set) var origin: PictureOrigin?
    private var source: Pictures.Source?
    /// What is drawn until the picture that `origin` asks for is decoded.
    private(set) var shown: DecodedPicture?
    private(set) var shownKey: Pictures.Key?
    /// What `shown` is of.
    private var shownOrigin: PictureOrigin?
    private var wanted: Pictures.Key?
    /// A size that the file didn't give, while another one is shown.
    private var refused: Pictures.Key?
    /// The size of a file's picture came, or there is none. Nil for an asset.
    var onMeasure: (() -> Void)?
    var onRefusal: ((PictureRefusal) -> Void)?
    var scaling = "fit" { didSet { needsDisplay = true } }

    init(from pictures: Pictures = .shared) {
        self.pictures = pictures
        super.init(frame: .zero)
        setAccessibilityElement(false)
        setAccessibilityRole(.image)
        // Without this VoiceOver takes the picture for a disabled one.
        setAccessibilityEnabled(true)
    }

    required init?(coder: NSCoder) { fatal("Picture is not archived") }

    /// Show the asset `name`.
    func show(_ name: String) {
        if name == self.name, source != nil { return }
        let source = pictures.source(name)
        self.name = name
        self.origin = .asset(name)
        self.source = source
        needsDisplay = true
    }

    /// Show the picture in `range`, or none. What the view drew of another file goes at once,
    /// because it can be a photo of somebody else.
    func show(_ range: FileRange?) {
        let origin = range.map { PictureOrigin.file($0.version) }
        // When a person chooses a refused file again it comes with a new handle.
        if origin == self.origin, !isRefused { return }
        want(nil)
        (self.origin, source, refused) = (origin, nil, nil)
        (shown, shownKey, shownOrigin) = (nil, nil, nil)
        needsDisplay = true
        guard let range else { return }
        source = pictures.size(of: range).map { .pixels($0) } ?? .waiting(range)
        measure()
    }

    /// Ask for the size of a file's picture. A view without a size is never drawn, so this can't wait for that.
    private func measure() {
        guard case .waiting(let range) = source else { return }
        let key = Pictures.Key(.file(range.version), nil)
        guard key != wanted else { return }
        wanted = key
        pictures.measure(range, for: self)
    }

    var isRefused: Bool {
        if case .refused = source { true } else { false }
    }

    /// Name the image to VoiceOver, or (empty) leave it out as decorative.
    func label(_ text: String) {
        setAccessibilityLabel(text.isEmpty ? nil : text)
        setAccessibilityElement(!text.isEmpty)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // A decode that was given up is asked for again by the next draw.
        if window == nil {
            want(nil)
        } else {
            needsDisplay = true
            measure()
        }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsDisplay = true
    }

    /// The author's height, if the width has no bound of its own.
    var height: Double?

    func layoutAnswer(width: Double?) -> LayoutAnswer {
        guard let size = source?.size, size.width > 0, size.height > 0 else { return LayoutAnswer() }
        let ratio = Double(size.height / size.width)
        if let width { return LayoutAnswer(width: width, height: width * ratio) }
        if let height { return LayoutAnswer(width: height / ratio, height: height) }
        return LayoutAnswer(width: Double(size.width), height: Double(size.height))
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let source else { return }
        switch source {
        case .gone:
            want(nil)
            (shown, shownKey) = (nil, nil)
        case .waiting: break
        case .refused: drawRefusal()
        case .vector(let image):
            want(nil)
            (shown, shownKey) = (nil, nil)
            draw(image, of: image.size)
        case .pixels(let file):
            let pixels = convertToBacking(place(file.size)).size
            guard let origin else { return }
            let key = Pictures.Key(origin, file.halvings(toCover: abs(pixels.width), abs(pixels.height)))
            if key == shownKey || key == refused {
                want(nil)
            } else if let picture = pictures.find(key) {
                want(nil)
                (shown, shownKey, shownOrigin) = (picture, key, origin)
            } else {
                if shownKey?.origin != origin, let picture = pictures.larger(than: key) { (shown, shownKey, shownOrigin) = (picture, nil, origin) }
                want(key, file)
            }
            if let shown { draw(shown.image, of: shown.size) }
        }
    }

    /// The picture that this view waited for is decoded.
    func take(_ key: Pictures.Key, _ picture: DecodedPicture) {
        wanted = nil
        (shown, shownKey, shownOrigin) = (picture, key, key.origin)
        needsDisplay = true
    }

    func measured(_ file: PictureFile) {
        guard case .waiting(let range) = source else { return }
        wanted = nil
        source = .pixels(file.at(range))
        needsDisplay = true
        onMeasure?()
    }

    /// What is drawn of the file stays, if anything is.
    func refuse(_ key: Pictures.Key, _ why: PictureRefusal) {
        wanted = nil
        needsDisplay = true
        guard shown == nil else {
            refused = key
            return
        }
        source = .refused
        onMeasure?()
        onRefusal?(why)
    }

    func pictureChanged() { needsDisplay = true }

    /// The picture that this view waited for can't be made. What it draws of
    /// that asset stays, and that of another one goes.
    func fail(_ key: Pictures.Key) {
        if shownOrigin != key.origin { (shown, shownKey) = (nil, nil) }
        needsDisplay = true
    }

    private func want(_ key: Pictures.Key?, _ file: PictureFile? = nil) {
        guard key != wanted else { return }
        if let wanted { pictures.withdraw(wanted, self) }
        wanted = key
        guard let key, let file else { return }
        if pictures.request(key, file, for: self) { LayoutCounts.countDecode(self) }
    }

    /// A grey photo, so that the place doesn't look as if it were empty.
    private func drawRefusal() {
        let side = min(bounds.width, bounds.height) / 2
        let look = NSImage.SymbolConfiguration(pointSize: side, weight: .regular).applying(NSImage.SymbolConfiguration(paletteColors: [Host.color("tertiary-label")]))
        guard side >= 4, let symbol = symbolImage("photo")?.withSymbolConfiguration(look) else { return }
        let factor = min(1, 2 * side / max(symbol.size.width, symbol.size.height))
        let size = NSSize(width: symbol.size.width * factor, height: symbol.size.height * factor)
        let place = NSRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2, width: size.width, height: size.height)
        symbol.draw(in: place, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    private func draw(_ image: NSImage, of size: NSSize) {
        NSBezierPath(rect: bounds).addClip()
        image.draw(in: place(size), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    /// Where an image of `size` goes in the view.
    private func place(_ size: NSSize) -> NSRect {
        let box = bounds
        var width = size.width
        var height = size.height
        switch scaling {
        case "stretch":
            width = box.width
            height = box.height
        case "fit", "fill":
            let across = box.width / size.width
            let down = box.height / size.height
            let factor = scaling == "fill" ? max(across, down) : min(across, down)
            width = size.width * factor
            height = size.height * factor
        default:  // original
            break
        }
        return NSRect(x: box.origin.x + (box.width - width) / 2, y: box.origin.y + (box.height - height) / 2, width: width, height: height)
    }

    /// The file's size in pixels, or in points if it has none.
    var pixels: (Int, Int) {
        switch source {
        case .pixels(let file): (file.wide, file.high)
        case .vector(let image): (Int(image.size.width), Int(image.size.height))
        case .gone, .waiting, .refused, nil: (0, 0)
        }
    }
}

extension Host {
    /// The words of an image's `scaling` attribute.
    static func imageScaling(_ word: String) -> String {
        switch word {
        case "fit", "fill", "stretch", "original": return word
        default: fatal("image scaling \(word) is not fit, fill, stretch or original")
        }
    }
}
