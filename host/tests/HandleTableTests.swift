import Foundation
import Synchronization

@MainActor
enum HandleTableTests {
    private final class ReleaseProbe: HeldResource {
        private(set) var calls = 0
        func released() { calls += 1 }
    }

    private static let file = FileEntry(path: "/example.txt", size: 17, name: "example.txt", mime: "text/plain")

    static let cases: [Case] = [
        Case("HandleTableTests.mintedTokenResolves") {
            let table = HandleTable()
            let box = try require(table.mint(file, as: .file), "Failed to mint a handle.")
            let entry = try require(table.held(RocBoxU64.value(of: box), as: .file) as? FileEntry, "The token did not resolve.")
            try check(entry.path == file.path && entry.size == file.size &&
                      entry.name == file.name && entry.mime == file.mime, "The token resolved to the wrong file.")
        },
        Case("HandleTableTests.reusedSlotRejectsOldToken") {
            let table = HandleTable()
            let first = try require(table.mint(file, as: .file), "Failed to mint the first handle.")
            let stale = RocBoxU64.value(of: first)
            try check(table.route(RocBoxU64.allocation(of: first)), "Failed to retire the first handle.")
            _ = table.drainReleased()
            let next = try require(table.mint(file, as: .file), "Failed to mint a replacement handle.")
            try check(next == first, "The test must reuse the same slot.")
            try check(RocBoxU64.value(of: next) != stale, "The reused slot issued the same token.")
            try check(table.held(stale, as: .file) == nil, "The old token still resolves.")
            try check(table.held(RocBoxU64.value(of: next), as: .file) != nil, "The replacement token did not resolve.")
        },
        Case("HandleTableTests.fullAt64") {
            let table = HandleTable()
            for slot in 1...64 {
                try check(table.mint(file, as: .file) != nil, "Failed to mint handle \(slot) of 64.")
            }
            try check(table.mint(file, as: .file) == nil, "The table minted a 65th handle.")
        },
        Case("HandleTableTests.routeOutside") {
            let table = HandleTable()
            let outside = UnsafeMutableRawPointer.allocate(byteCount: 1, alignment: 1)
            defer { outside.deallocate() }
            try check(!table.route(outside), "The table claimed an outside allocation.")
        },
        Case("HandleTableTests.routeDead", fatalMessage: "roc_dealloc of a handle that is not live") {
            let table = HandleTable()
            _ = table.route(table.slots)
        },
        Case("HandleTableTests.routeRetired", fatalMessage: "roc_dealloc of a handle that is not live") {
            let table = HandleTable()
            let box = try require(table.mint(file, as: .file), "Failed to mint a handle.")
            let ptr = RocBoxU64.allocation(of: box)
            _ = table.route(ptr)
            _ = table.route(ptr)
        },
        Case("HandleTableTests.routeMisaligned", fatalMessage: "roc_dealloc of a handle that is not live") {
            let table = HandleTable()
            let box = try require(table.mint(file, as: .file), "Failed to mint a handle.")
            _ = table.route(RocBoxU64.allocation(of: box) + 1)
        },
        Case("HandleTableTests.invalidToken") {
            let table = HandleTable()
            let box = try require(table.mint(file, as: .file), "Failed to mint a handle.")
            let token = RocBoxU64.value(of: box)
            let invalidTokens: [UInt64] = [0, token & ~0xffff, (token & ~0xffff) | 65, token & 0xff_ffff]
            for invalid in invalidTokens {
                try check(table.held(invalid, as: .file) == nil, "Lookup accepted invalid token \(invalid).")
                try check(!table.update(invalid, with: file, as: .file), "Update accepted invalid token \(invalid).")
            }
        },
        Case("HandleTableTests.pageDeallocKeepsBatchFile") {
            let box = try require(pageHandles.mint(file, as: .file), "Failed to mint a page file.")
            let token = RocBoxU64.value(of: box)
            rocDealloc(RocBoxU64.allocation(of: box), RocBoxU64.alignment)
            try check(pageHandles.held(token, as: .file) == nil, "Deallocation left the page handle live.")
            try check(pageHandles.batchFile(token) === file, "Deallocation dropped the file before its batch ran.")
            try check(pageHandles.drainReleased() == [token], "The page did not drain the released token.")
            try check(pageHandles.batchFile(token) == nil, "The page batch path resolved a drained token.")
        },
        Case("HandleTableTests.pageDropDrainsFinalHandle") {
            let resource = ReleaseProbe()
            let box = try require(pageHandles.mint(resource, as: .testOnly), "Failed to mint a page resource.")
            let token = RocBoxU64.value(of: box)
            var keys: [UInt8] = []
            for tag: UInt8 in [2, 5, 6, 10, 11, 14] {
                keys.append(tag)
                let length: UInt32 = switch tag {
                case 10: 2
                case 14: 1
                default: 4
                }
                Wire.putU32(&keys, length)
                keys += Array(repeating: 0, count: Int(length))
            }
            var stub = EngineStubResults()
            stub.keys = .ownedBytes(keys)
            defer { stub.keys.releaseBytes() }
            stub.`init` = InitForHost(cmds: .empty, state: box, work: .empty)
            stub.dropCall = { state, commands, work in
                commands.releaseBytes()
                work.releaseBytes()
                guard let state else { fatal("page drop did not receive its state") }
                rocDealloc(RocBoxU64.allocation(of: state), RocBoxU64.alignment)
            }
            roc_test_engine_set_results(stub)
            let engine = EngineInstance()
            _ = engine.mount()
            try check(resource.calls == 0, "A mounted engine lost its state handle.")
            engine.drop()
            let releasedAtDrop = resource.calls
            let pendingAfterDrop = pageHandles.drainReleased()
            engine.drop()
            var calls = [EngineStubCall](repeating: ROC_TEST_ASK, count: 4)
            let count = roc_test_engine_calls(&calls, calls.count)
            try check(releasedAtDrop == 1 && pendingAfterDrop.isEmpty,
                      "Engine drop left a released handle waiting for another turn.")
            try check(resource.calls == 1 && pageHandles.held(token, as: .testOnly) == nil &&
                      Array(calls.prefix(count)) == [ROC_TEST_KEYS, ROC_TEST_INIT, ROC_TEST_DROP],
                      "Repeated teardown released the resource again or kept its token.")
        },
        Case("HandleTableTests.workerAnswerKeepsRetiredFileUntilDrain") {
            registerWorkers()
            defer { workerRuntimeHooks = nil }
            var stub = EngineStubResults()
            stub.workCall = { job, handles in
                job.releaseBytes()
                guard handles.length == 1, let elements = handles.elements else { return .empty }
                let box = elements.load(as: UnsafeMutableRawPointer.self)
                var answer: [UInt8] = []
                Wire.putU32(&answer, 1)
                Wire.putU64(&answer, RocBoxU64.value(of: box))
                // The Roc answer carries the token after dropping its only box.
                rocDealloc(RocBoxU64.allocation(of: box), RocBoxU64.alignment)
                rocDealloc(elements - Int(ROC_BOX_U64_LIST_HEADER_BYTES), MemoryLayout<Int>.alignment)
                return .ownedBytes(answer)
            }
            roc_test_engine_set_results(stub)

            let replied = DispatchSemaphore(value: 0)
            let expectedFile = file
            let result = Mutex((deliveredFile: false, drained: false))
            let worker = WorkerThread(seq: 0) { worker, reply in
                if case .answered(_, .done(_, let files, _)) = reply {
                    let firstToken: UInt64 = (1 << 24) | (1 << 16) | 1
                    result.withLock {
                        $0.deliveredFile = files.count == 1 && files.first === expectedFile
                        $0.drained = worker.table.liveCount == 0 && worker.table.batchFile(firstToken) == nil
                    }
                }
                replied.signal()
            }
            worker.send(.run(JobOrder(id: 1, task: "file", mode: .work, payload: [], files: [file],
                                      prepare: [], prepareFiles: [], maxOutput: 0)))
            worker.send(.exit)
            guard replied.wait(timeout: .now() + 5) == .success else { fatal("the worker test did not reply") }
            try check(result.withLock { $0.deliveredFile }, "The worker answer lost its retired file before copying the entry.")
            try check(result.withLock { $0.drained }, "The worker answer still held the token after draining.")
        },
        Case("HandleTableTests.drainReleasedOnce") {
            let table = HandleTable()
            let first = try require(table.mint(file, as: .file), "Failed to mint the first handle.")
            let kept = try require(table.mint(file, as: .file), "Failed to mint the kept handle.")
            let last = try require(table.mint(file, as: .file), "Failed to mint the last handle.")
            let firstToken = RocBoxU64.value(of: first), lastToken = RocBoxU64.value(of: last)
            try check(table.route(RocBoxU64.allocation(of: first)), "Failed to retire the first handle.")
            try check(table.route(RocBoxU64.allocation(of: last)), "Failed to retire the last handle.")
            try check(table.held(firstToken, as: .file) == nil, "Ordinary lookup accepted a retired handle.")
            try check(!table.update(firstToken, with: file, as: .file), "Update accepted a retired handle.")
            try check(table.batchFile(firstToken) === file, "The batch lost its file before draining.")

            let released = table.drainReleased()
            try check(released.count == 2 && Set(released) == [firstToken, lastToken], "Drain reported the wrong tokens.")
            try check(table.drainReleased().isEmpty, "A release was reported twice.")
            try check(table.batchFile(firstToken) == nil && table.batchFile(lastToken) == nil,
                      "Drained file tokens still resolve in the batch path.")
            try check(table.held(RocBoxU64.value(of: kept), as: .file) != nil && table.liveCount == 1, "Drain retired a live handle.")
        },
    ]
}
