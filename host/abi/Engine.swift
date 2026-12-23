// The engine instance across the ABI, through the generated glue.

import Foundation
import HostCore
import RocABI

// MARK: - The engine across the ABI

/// The engine instance: one opaque state box and the two recycled buffers.
/// Every value crosses through the generated glue (`RocGlueCore.swift`).
@MainActor
final class EngineInstance {
    private var state: RocBox? = nil
    private var cmds = RocList.empty
    private var work = RocList.empty
    private(set) var dropped = false

    static let effectNode = Wire.effectNode

    var version: UInt32 { Roc.versionForHost() }

    /// The last turn's work record, as bytes (`count:u32 (counter:u64)*`,
    /// then the cleanups that ran). The host never reads the counters: a
    /// spec's `metrics` step prints them for the tool to decode.
    var workRecord: [UInt8] { work.bytes }

    /// Keys belong to this call, including a dynamically appended
    /// worker-catalogue marker. Static data has a zero reference count.
    func declarations() -> Declarations {
        let list = Roc.keysForHost()
        defer { list.releaseBytes() }
        return Declarations(list.bytes)
    }

    /// Mount with the boot facts the declarations ask for; returns the
    /// mount batch.
    func mount(now: Int64? = nil, specEnvironment: [[UInt8]: String]? = nil, grants: GrantTable, media: ([String]) -> [UInt8]) -> [UInt8] {
        bootDeclarations = declarations()
        do { try grants.validateWorkerDeclarations(present: bootDeclarations.hasWorkers) }
        catch { fatal(String(describing: error)) }
        return take(Roc.initForHost(.ownedBytes(bootBytes(bootDeclarations, media: media(bootDeclarations.mediaQueries), now: now, specEnvironment: specEnvironment))))
    }

    /// The immutable facts requested by the program, read at mount.
    private(set) var bootDeclarations = Declarations()

    /// Teardown (`roc_engine_drop`), once: the state and both buffers move
    /// into Roc. Later calls do nothing.
    func drop() {
        guard let current = state, !dropped else { return }
        state = nil
        dropped = true
        Roc.dropForHost(current, cmds, work)
        cmds = .empty
        work = .empty
    }

    /// Reload's retirement: the engine takes no more turns, and its state
    /// is left unreleased (`Host.retire`).
    func abandon() {
        state = nil
        dropped = true
        cmds = .empty
        work = .empty
    }

    /// One turn; returns its command batch. The state and both buffers move
    /// into Roc and come back in the result.
    func event(node: UInt32, handler: UInt32, payload: [UInt8]) -> [UInt8] {
        guard let current = state else {
            if dropped { return [] }
            fatal("event before mount")
        }
        state = nil
        return take(Roc.eventForHost(current, cmds, work, node, handler, .ownedBytes(payload)))
    }

    /// A handles-kind turn: the record and the handles minted for it
    /// move into Roc with the state and both buffers.
    func handles(node: UInt32, handler: UInt32, record: [UInt8], handles: [UnsafeMutableRawPointer]) -> [UInt8] {
        guard let current = state else { fatal("event before mount") }
        state = nil
        return take(Roc.handlesForHost(current, cmds, work, node, handler, .ownedBytes(record), .ownedBoxesU64(handles)))
    }

    /// Run the handler of a service answer in the turn that it shares with
    /// those around it. The record and its handles move into Roc. `settle` ends
    /// the turn, and no other entry may come before it.
    func collect(request: UInt32, record: [UInt8], handles: [UnsafeMutableRawPointer]) {
        guard let current = state else {
            if dropped { return }
            fatal("an answer before mount")
        }
        state = nil
        state = Roc.collectForHost(current, request, .ownedBytes(record), .ownedBoxesU64(handles))
    }

    /// End the turn that the collected answers share, and return its batch.
    func settle() -> [UInt8] {
        guard let current = state else { return [] }
        state = nil
        return take(Roc.settleForHost(current, cmds, work))
    }

    private func take(_ step: InitForHost) -> [UInt8] {
        state = step.state
        cmds = step.cmds
        work = step.work
        return cmds.bytes
    }
}
