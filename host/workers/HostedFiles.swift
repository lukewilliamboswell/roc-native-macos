import HostCore
import RocABI

/// The hosted functions for files and builders. Each runs on the worker
/// thread inside a job's call; anywhere else it is a contract error. A hosted
/// function owns its list arguments and releases them. When one must unwind
/// the call (a stop, a resource limit, a file the host cannot write), it
/// decides with no Swift object still live in its frame, since unwinding skips
/// the frame. It must not wait, and must not use main-actor state.
extension RocHosted {
    static func hostedRead(_ token: UInt64, _ start: UInt64, _ len: UInt64) -> UInt8 {
        let context = WorkerContext.job("File.read!")
        guard context.pointee.thread.files.holds(token, start, len) else { return 1 }
        // The list is allocated first, because that can end the job.
        let list = RocList.unfilledBytes(Int(len))
        context.pointee.thread.files.read(token, start, into: list)
        return 0
    }

    static func hostedDigest(_ token: UInt64, _ start: UInt64, _ len: UInt64, _ before: UInt64, _ total: UInt64, _ reports: UInt8) -> UInt8 {
        let context = WorkerContext.job("File.sha256!")
        guard context.pointee.thread.files.holds(token, start, len) else { return 1 }
        let whole = reports == 0 ? nil : ProgressReport(done: before, total: reports == 2 ? total : nil)
        if let whole {
            let refused = context.pointee.thread.report(whole, at: context.pointee.system.time)
            guard refused == 0 else { return refused }
        }
        // As in `hostedRead`.
        let list = RocList.unfilledBytes(JobDigest.count)
        context.pointee.thread.files.digest(token, start, len, into: list, reportingAfter: whole)
        return 0
    }

    static func hostedReadBytes() -> RocList {
        WorkerContext.job("File.read!").pointee.thread.files.takeRead()
    }

    static func hostedSize(_ token: UInt64) -> UInt64 {
        let context = WorkerContext.job("Builder.finish!")
        return context.pointee.thread.files.size(token)
    }

    static func hostedMime(_ token: UInt64) -> RocList {
        let context = WorkerContext.job("Files.stored!")
        return context.list(Array(context.pointee.thread.files.mime(token).utf8))
    }

    static func hostedMint() -> UnsafeMutableRawPointer {
        let context = WorkerContext.job("Files.build!")
        if let box = context.pointee.thread.files.mintEmpty() { return box }
        context.fault(.resourceLimit, "resource_limit: a worker job holds more than 256 files and builders at once")
    }

    static func hostedOpen(_ token: UInt64, _ name: RocList, _ mime: RocList) -> UInt8 {
        let context = WorkerContext.job("Files.build!")
        var status: UInt8?
        do throws(RunFolder.Failure) {
            status = try context.pointee.thread.files.open(token, String(decoding: name.bytes, as: UTF8.self), String(decoding: mime.bytes, as: UTF8.self))
        } catch { context.say("executor: the host could not create a temporary file for a builder: \(error.message)") }
        name.releaseBytes()
        mime.releaseBytes()
        if let status { return status }
        context.faultAsSaid(.executor)
    }

    static func hostedAppend(_ token: UInt64, _ bytes: RocList) -> UInt8 {
        let context = WorkerContext.job("Builder.append!")
        let status = context.pointee.thread.files.append(token, UnsafeRawBufferPointer(start: bytes.elements, count: bytes.length))
        bytes.releaseBytes()
        if let status { return status }
        context.fault(.executor, "executor: the host could not write a builder's temporary file")
    }

    static func hostedAppendFile(_ token: UInt64, _ file: UInt64, _ start: UInt64, _ len: UInt64) -> UInt8 {
        let context = WorkerContext.job("Builder.append_file!")
        return context.pointee.thread.files.appendFile(token, file, start, len)
    }

    static func hostedFinish(_ token: UInt64) -> UInt8 {
        let context = WorkerContext.job("Builder.finish!")
        if let status = context.pointee.thread.files.finish(token) { return status }
        context.fault(.executor, "executor: the host could not write a builder's temporary file")
    }

    static func hostedStore(_ token: UInt64, _ start: UInt64, _ len: UInt64, _ key: RocList) -> UInt8 {
        let context = WorkerContext.waitingJob("Files.store!", releasing: key)
        let held = context.pointee.thread.files.store(token, start, len, String(decoding: key.bytes, as: UTF8.self))
        key.releaseBytes()
        if held { return 0 }
        context.fault(.contract, "contract: Files.store! was given a file the job does not hold")
    }

    static func hostedStored(_ key: RocList) -> UInt8 {
        let context = WorkerContext.waitingJob("Files.stored!", releasing: key)
        context.pointee.thread.files.ask(.read, String(decoding: key.bytes, as: UTF8.self))
        key.releaseBytes()
        return 0
    }

    static func hostedRemoveStored(_ key: RocList) -> UInt8 {
        let context = WorkerContext.waitingJob("Files.remove!", releasing: key)
        context.pointee.thread.files.ask(.remove, String(decoding: key.bytes, as: UTF8.self))
        key.releaseBytes()
        return 0
    }

    static func hostedAsset(_ name: RocList) -> UInt8 {
        let context = WorkerContext.waitingJob("Files.asset!", releasing: name)
        context.pointee.thread.files.askAsset(String(decoding: name.bytes, as: UTF8.self))
        name.releaseBytes()
        return 0
    }

    static func hostedAnswerStored(_ token: UInt64) -> UInt8 {
        let context = WorkerContext.job("Files.stored!")
        if let status = context.pointee.thread.files.takeAnswer(token) { return status }
        context.fault(.contract, "contract: a stored file has no answer or was given a handle in use")
    }
}
