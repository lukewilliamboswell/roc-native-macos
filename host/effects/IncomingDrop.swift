import AppKit
import HostCore
import RocABI
import Synchronization

/// The folder that the files of one drop come to. The sender chooses their names, so only
/// what lies directly in here is ever taken or removed. It goes once the sender has answered,
/// with all that is still in it.
final class DropFolder: Sendable {
    private static let made = Atomic<UInt64>(0)

    let path: String

    /// Blocks, so it runs off the main thread.
    init() throws(RunFolder.Failure) {
        path = try RunFolder.current.path() + "/drop-\(Self.made.add(1, ordering: .relaxed).newValue)"
        guard mkdir(path, 0o700) == 0 else { throw RunFolder.Failure(path) }
    }

    deinit {
        let folder = path as NSString
        let holder = folder.deletingLastPathComponent, name = folder.lastPathComponent
        guard Thread.isMainThread else { return RunFolder.remove(name, from: holder) }
        HandleClosing.files.add { _ in RunFolder.remove(name, from: holder) }
    }

    /// Take a file that the sender has written out of here, so that a second one of this name can't
    /// replace it. Nil for what is not a file or not in here.
    func take(_ sent: String) -> DroppedFile {
        guard let name = name(of: sent), let file = TempFile.take(path + "/" + name) else { return .gone }
        return .received(file, name: name)
    }

    /// Remove what a sender that failed left at `sent`.
    func discard(_ sent: String) {
        if let name = name(of: sent) { RunFolder.remove(name, from: path) }
    }

    /// The name in here of what is at `sent`, or nil when it is elsewhere. The two paths can
    /// be written in different ways, so this compares what they lead to.
    private func name(of sent: String) -> String? {
        let name = FileEntry.name(at: sent)
        guard name != ".", name != ".." else { return nil }
        var there = stat(), here = stat()
        guard fstatat(AT_FDCWD, sent, &there, AT_SYMLINK_NOFOLLOW) == 0, fstatat(AT_FDCWD, path + "/" + name, &here, AT_SYMLINK_NOFOLLOW) == 0,
              there.st_dev == here.st_dev, there.st_ino == here.st_ino else { return nil }
        return name
    }
}

/// Makes the folders of drops off the main thread. One is made while a promise is still over
/// a zone, so that the sender can be asked before macOS ends the drop.
@MainActor
final class DropFolders {
    static let current = DropFolders()
    private nonisolated static let queue = DispatchQueue(label: "roc-native-macos.drops.folders", qos: .userInitiated)

    private var spare: DropFolder?
    private var isMaking = false
    private var waiting: [(DropFolder?) -> Void] = []

    func prepare() {
        guard spare == nil, !isMaking else { return }
        isMaking = true
        Self.queue.async {
            let folder = try? DropFolder()
            MainActorHop.post { self.made(folder) }
        }
    }

    /// `body` runs at once if a folder is ready. It gets nil when none can be made.
    func take(_ body: @escaping (DropFolder?) -> Void) {
        if let spare {
            self.spare = nil
            return body(spare)
        }
        waiting.append(body)
        prepare()
    }

    private func made(_ folder: DropFolder?) {
        isMaking = false
        guard !waiting.isEmpty else { return spare = folder }
        let body = waiting.removeFirst()
        if !waiting.isEmpty { prepare() }
        body(folder)
    }
}

/// A file that another app promises in a drag, and writes only once it is dropped. The one of
/// AppKit is the only one, and a spec wraps it to answer as macOS does after a real drag.
@MainActor
protocol PromiseReceiver: AnyObject {
    func receivePromisedFiles(atDestination folder: URL, options: [AnyHashable: Any], operationQueue: OperationQueue,
                              reader: @escaping @Sendable (URL, (any Error)?) -> Void)
    var fileNames: [String] { get }
}

extension NSFilePromiseReceiver: PromiseReceiver {}

struct IncomingPromise {
    static let types = NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }
    private static let queue = OperationQueue()

    let receiver: any PromiseReceiver

    /// Ask the sender for it. The answer is how many files come, because an older app can
    /// promise several at once. `arrived` runs for each on any thread.
    @MainActor
    func ask(for folder: DropFolder, _ arrived: @escaping @Sendable (DroppedFile) -> Void) -> Int {
        // The slash says that it is a folder, so nothing looks on the disk.
        let place = URL(fileURLWithPath: folder.path + "/")
        receiver.receivePromisedFiles(atDestination: place, options: [:], operationQueue: Self.queue) { @Sendable url, error in
            let sent = (url as NSURL).path ?? ""
            guard error == nil else {
                // There can be a part of the file.
                folder.discard(sent)
                return arrived(.gone)
            }
            arrived(folder.take(sent))
        }
        // The names are there only now.
        return max(1, receiver.fileNames.count)
    }
}

/// One thing of a drop.
enum DroppedThing {
    case file(GivenFile), promise(IncomingPromise)
}

/// A file of a drop once it is there, to be opened off the main thread.
enum DroppedFile: Sendable {
    case given(GivenFile), received(TempFile, name: String), gone
}

/// What a drop has, read from its pasteboard on the main thread.
struct DroppedThings {
    /// The files, as many as there was room for.
    var things: [DroppedThing] = []
    /// How many others there are: what there was no room for, and what is no file.
    var rest = 0

    /// All is read before this returns, because the pasteboard is there only while macOS
    /// delivers the drop. `heard` is told how many items another process was asked for.
    /// Apple gives a receiver only for a class that is read. One made of the data of an item crashes when it is asked.
    @MainActor
    static func read(_ board: any Pasteboard, room: Int, heard: (Int) -> Void) -> DroppedThings {
        let known = IncomingPromise.types + [.fileURL, PasteboardFiles.address]
        let offered = (board.pasteboardItems ?? []).count { item in
            let types = item.types
            return known.contains(where: types.contains)
        }
        guard offered > 0, room > 0 else { return DroppedThings(rest: offered) }
        // An item can offer a file and a promise of it, and is then the file. Beside a promise, the address
        // of a page on the web says only where the file is from.
        let found = board.readObjects(forClasses: [NSURL.self, NSFilePromiseReceiver.self], options: [.urlReadingFileURLsOnly: true]) ?? []
        heard(found.count)
        var things: [DroppedThing] = []
        for object in found {
            if let url = object as? NSURL {
                // To read it is to get access to it, which goes with this also when there is no room.
                let file = GivenFile(url)
                if url.isFileURL, things.count < room { things.append(.file(file)) }
            } else if let receiver = object as? any PromiseReceiver, things.count < room {
                things.append(.promise(IncomingPromise(receiver: receiver)))
            }
        }
        return DroppedThings(things: things, rest: max(0, offered - things.count))
    }
}

extension Pasteboard {
    /// Whether another app promises files here.
    @MainActor var hasPromises: Bool { types?.contains(where: IncomingPromise.types.contains) == true }
}

/// A drop on its way to the page. It waits for the files that are promised, and for the
/// drops before it on the same zone. The page then hears of all its files in one turn.
@MainActor
final class IncomingDrop {
    weak var target: Node?
    weak var owner: WindowHost?
    /// Quitting waits for this from the drop on.
    let job = FileJob()
    let given: InFlightClaim
    let rest: Int
    /// The files of each thing, in the order of the pasteboard.
    private var files: [[DroppedFile]] = []
    /// How many files the sender has not answered for, in all and for each promise by its place.
    private(set) var left = 0
    private var due: [Int: Int] = [:]
    private var isAsking = true, hasEnded = false
    /// Whether the person sees that it is on its way.
    private(set) var isShown = false
    private var whenShown: [() -> Void] = []
    private var changed: (() -> Void)?

    init(at target: Node, in owner: WindowHost, _ dropped: DroppedThings, waits: Bool, counting inFlight: InFlight) {
        (self.target, self.owner, rest) = (target, owner, dropped.rest)
        var promises: [(place: Int, promise: IncomingPromise)] = []
        for (place, thing) in dropped.things.enumerated() {
            switch thing {
            case .file(let file): files.append([.given(file)])
            case .promise(let promise):
                files.append([])
                promises.append((place, promise))
            }
        }
        given = InFlightClaim(waits || !promises.isEmpty ? .promised : .given, in: inFlight, job)
        guard !promises.isEmpty else {
            isAsking = false
            return
        }
        left = promises.count
        for (place, _) in promises { due[place] = 1 }
        DropFolders.current.take { self.ask(promises, in: $0) }
    }

    private func ask(_ promises: [(place: Int, promise: IncomingPromise)], in folder: DropFolder?) {
        isAsking = false
        guard !hasEnded else { return }
        guard let folder else {
            for (place, _) in promises { files[place] = [.gone] }
            (left, due) = (0, [:])
            changed?()
            return
        }
        for (place, promise) in promises {
            let count = promise.ask(for: folder) { [weak self] file in
                MainActorHop.post {
                    if let self { self.arrived(file, at: place) } else { Self.letGo([[file]]) }
                }
            }
            left += count - 1
            due[place]! += count - 1
        }
    }

    private func arrived(_ file: DroppedFile, at place: Int) {
        guard !hasEnded else { return Self.letGo([[file]]) }
        guard let waits = due[place], waits > 0 else {
            // It answered more often than it promised, so this ends no other wait. A file is still a file.
            if case .received = file { files[place].append(file) }
            return
        }
        files[place].append(file)
        due[place] = waits - 1
        left -= 1
        _ = job.next()
        if left == 0 { changed?() }
    }

    var isWhole: Bool { !isAsking && left == 0 }

    /// `changed` runs once, when all is there.
    func whenWhole(_ changed: @escaping () -> Void) { self.changed = changed }

    /// The files that came. Nothing more is taken after this.
    func take() -> [DroppedFile] {
        // The rest did not come.
        let all = files.flatMap { $0 } + Array(repeating: .gone, count: left)
        end()
        return all
    }

    func show() {
        guard !hasEnded, !isShown else { return }
        isShown = true
        let waiting = whenShown
        whenShown = []
        for body in waiting { body() }
    }

    /// `body` runs once the person sees it, or when it ends before that.
    func whenShown(_ body: @escaping () -> Void) {
        if isShown || hasEnded { body() } else { whenShown.append(body) }
    }

    /// Nobody gets the files any more.
    func cancel() {
        guard !hasEnded else { return }
        job.cancel()
        let files = files
        end()
        Self.letGo(files)
        given.end()
    }

    private func end() {
        (hasEnded, changed, files, left) = (true, nil, [], 0)
        let waiting = whenShown
        whenShown = []
        for body in waiting { body() }
    }

    /// To remove a file is a call to the system.
    private static func letGo(_ files: [[DroppedFile]]) {
        HandleClosing.files.add { [files] _ in _ = files }
    }
}

/// What a drop zone shows while files that were dropped there are on their way.
final class DropProgress: Surface {
    override class var usualFill: NSColor { .windowBackgroundColor }
    override var usualBorder: Stroke { .solid(.separatorColor, 1) }

    private let spinner = ProgressIndicator(style: .spinning)
    let button = StopButton(title: "Stop", target: nil, action: nil)
    private let stop: () -> Void

    init(stop: @escaping () -> Void) {
        self.stop = stop
        super.init()
        border = usualBorder
        spinner.controlSize = .small
        spinner.apply(.indeterminate)
        spinner.setAccessibilityLabel("Receiving files")
        button.bezelStyle = .push
        button.controlSize = .small
        button.target = self
        button.action = #selector(pressed(_:))
        button.setAccessibilityLabel("Stop receiving files")
        addSubview(spinner)
        addSubview(button)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    @objc private func pressed(_ sender: NSButton) {
        if !sender.isHiddenOrHasHiddenAncestor { stop() }
    }

    /// Put it in the middle of the zone, over what the app has there.
    func place(in bounds: NSRect) {
        let gap = 8.0, side = 16.0, size = button.fittingSize
        let width = side + size.width + 3 * gap, height = max(side, size.height) + 2 * gap
        frame = NSRect(x: ((bounds.width - width) / 2).rounded(), y: ((bounds.height - height) / 2).rounded(), width: width, height: height)
        spinner.frame = NSRect(x: gap, y: (height - side) / 2, width: side, height: side)
        button.frame = NSRect(x: side + 2 * gap, y: (height - size.height) / 2, width: size.width, height: size.height)
    }
}

/// A button of the host in an element of the app, so no node says that Tab stops there.
final class StopButton: NSButton {}
