import HostCore
import RocABI
import RocHost
import Synchronization

/// A call of `FolderHost`, from its start to its answer. The disk's part of it runs in
/// `FolderEntry.jobs`, and the job holds no thread meanwhile.
private final class FolderCall: WaitingCall {
    /// What came from the disk. Its handles are minted on the job's coroutine.
    enum Found: Sendable {
        case file(FileEntry)
        case folder(FolderEntry)
        /// The first piece has the listing that the others come from.
        case piece([UInt8], of: FolderListing?)
        case end
        case problem(FolderProblem)
    }

    private static let endOfListing: UInt8 = 190

    private final class Arrival: Sendable {
        let event = WaitEvent()
        let found = Mutex<Found?>(nil)
    }

    private let arrival = Arrival()
    private let job: FileJob
    /// The listing that the call reads stays open until the answer.
    private var pinned: UInt64?

    init(pinned: UInt64? = nil, in context: UnsafeMutablePointer<WorkerContext>, _ body: @escaping @Sendable (FileJob) throws(FolderProblem) -> Found) {
        self.pinned = pinned
        job = FileJob(counting: context.pointee.thread.files.work)
        FolderEntry.jobs.add(job) { [arrival] job in
            let found: Found
            do throws(FolderProblem) {
                found = try body(job)
            } catch {
                found = .problem(error)
            }
            arrival.found.withLock { $0 = found }
            arrival.event.set()
        }
    }

    /// A job that was stopped leaves its call behind.
    deinit { _ = FolderEntry.jobs.cancel(job) }

    let milliseconds = UInt64(ZL_NO_DEADLINE)

    func next(in context: UnsafeMutablePointer<WorkerContext>) -> OpaquePointer? {
        arrival.found.withLock { $0 == nil } ? arrival.event.event : nil
    }

    func answer(in context: UnsafeMutablePointer<WorkerContext>) -> RocList {
        guard let found = arrival.found.withLock({ $0.take() }) else { fatal("a folder's call was asked for an answer that it does not have") }
        let table = context.pointee.thread.table
        if let pinned { table.unpin(pinned, as: .listing) }
        func minted(_ resource: HostResource, _ kind: HandleKind, then rest: (inout [UInt8]) -> Void) -> [UInt8] {
            // What the job has let go gives its place.
            _ = table.drainReleased()
            guard let box = table.mint(resource, as: kind) else { return [FolderProblem.tooManyHandles.status] }
            var bytes: [UInt8] = [0]
            Wire.putU64(&bytes, RocBoxU64.value(of: box))
            rest(&bytes)
            return bytes
        }
        let bytes: [UInt8] = switch found {
        case .file(let file):
            minted(file, .file) {
                Wire.putU64(&$0, file.size)
                Wire.putStr(&$0, file.name)
                Wire.putStr(&$0, file.mime)
            }
        case .folder(let folder): minted(folder, .folder) { Wire.putStr(&$0, folder.name) }
        case .piece(let piece, let listing?): minted(listing, .listing) { $0 += piece }
        case .piece(let piece, nil): [0] + piece
        case .end: [Self.endOfListing]
        case .problem(let problem): [problem.status]
        }
        return context.list(bytes)
    }
}

/// The folder of a call, which holds it itself from then on.
private func folder(_ token: UInt64, for effect: String) -> (UnsafeMutablePointer<WorkerContext>, FolderEntry) {
    let (context, resource) = WorkerContext.job(effect, uses: token, as: .folder)
    let table = context.pointee.thread.table
    table.unpin(token, as: .folder)
    // Folders that the job has let go no longer count against what the app may hold.
    _ = table.drainReleased()
    guard let folder = resource as? FolderEntry else { fatal("a folder's handle has no folder") }
    return (context, folder)
}

// The worker runtime begins a call with one of these (host/zig/src/folder.zig). Each
// returns before the coroutine lets its thread go.

/// `isFolder:u8 path:rest`
@_cdecl("zl_host_folder_open")
public func folderOpens(_ token: UInt64, _ request: RocList) {
    guard WorkerContext.task() != nil else { return request.releaseBytes() }
    let bytes = request.bytes
    request.releaseBytes()
    let (context, folder) = folder(token, for: "Folder.open_file!")
    let isFolder = bytes[0] == 1, asked = bytes[1...]
    context.pointee.thread.call = FolderCall(in: context) { job throws(FolderProblem) in
        let path = try FolderPath(Array(asked))
        return isFolder ? .folder(try folder.folder(at: path, for: job)) : .file(try folder.file(at: path, for: job))
    }
}

@_cdecl("zl_host_folder_entries")
public func folderLists(_ token: UInt64, _ withHidden: UInt8) {
    guard WorkerContext.task() != nil else { return }
    let (context, folder) = folder(token, for: "Folder.entries")
    context.pointee.thread.call = FolderCall(in: context) { job throws(FolderProblem) in
        let listing = try folder.listing(withHidden: withHidden != 0)
        return try listing.piece(0, for: job).map { .piece($0, of: listing) } ?? .end
    }
}

@_cdecl("zl_host_folder_more")
public func folderListsMore(_ token: UInt64, _ number: UInt64) {
    guard WorkerContext.task() != nil else { return }
    let (context, resource) = WorkerContext.job("Folder.entries", uses: token, as: .listing)
    guard let listing = resource as? FolderListing else { fatal("a listing's handle has no listing") }
    context.pointee.thread.call = FolderCall(pinned: token, in: context) { job throws(FolderProblem) in
        try listing.piece(number, for: job).map { .piece($0, of: nil) } ?? .end
    }
}

extension RocHosted {
    static func folderHostBoxed(_ token: UInt64) -> UnsafeMutableRawPointer {
        let context = WorkerContext.job("Folder.entries")
        if let box = HandleKind.of(token).flatMap({ context.pointee.thread.table.box(token, as: $0) }) { return box }
        context.fault(.contract, "contract: a handle that a folder opened has no box")
    }
}

// Swift checks each exported function's C type against its declaration in
// zl.h when this file also uses that declaration. Never call this function.
private func checkFolderSignatures() {
    zl_host_folder_open(0, RocList())
    zl_host_folder_entries(0, 0)
    zl_host_folder_more(0, 0)
}
