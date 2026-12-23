import HostCore
import RocABI

/// The hosted functions for files and builders. Each runs on the worker
/// thread inside a job's call; anywhere else it is a contract error. A hosted
/// function owns its list arguments and releases them. When one must unwind
/// the call (a stop, a resource limit, a file the host cannot write), it
/// decides with no Swift object still live in its frame, since unwinding skips
/// the frame. It must not wait, and must not use main-actor state.
extension RocHosted {
    static func hostedRead(_ token: UInt64, _ start: UInt64, _ len: UInt64) -> RocList {
        let context = WorkerContext.job("File.read!")
        // Before the host has a copy, so that the job can end here.
        let size = context.pointee.thread.files.size(token)
        if start <= size, len <= size - start { context.reserve(Int(clamping: len)) }
        guard let bytes = context.pointee.thread.files.read(token, start, len) else { return .empty }
        return context.list(bytes)
    }

    static func hostedSize(_ token: UInt64) -> UInt64 {
        let context = WorkerContext.job("Builder.finish!")
        return context.pointee.thread.files.size(token)
    }

    static func hostedMint() -> UnsafeMutableRawPointer {
        let context = WorkerContext.job("Files.build!")
        if let box = context.pointee.thread.files.mintEmpty() { return box }
        context.fault(.resourceLimit, "resource_limit: a worker job holds more than 64 files and builders at once")
    }

    static func hostedOpen(_ token: UInt64, _ name: RocList, _ mime: RocList, _ from: UInt64, _ start: UInt64, _ len: UInt64) -> UInt8 {
        let context = WorkerContext.job("Files.build!")
        let status = context.pointee.thread.files.open(token, String(decoding: name.bytes, as: UTF8.self), String(decoding: mime.bytes, as: UTF8.self), from, start, len)
        name.releaseBytes()
        mime.releaseBytes()
        if let status { return status }
        context.fault(.executor, "executor: the host could not create a temporary file for a builder")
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
        if let status = context.pointee.thread.files.appendFile(token, file, start, len) { return status }
        context.fault(.executor, "executor: the host could not copy a file into a builder")
    }

    static func hostedFinish(_ token: UInt64, _ file: UInt64) -> UInt8 {
        let context = WorkerContext.job("Builder.finish!")
        if let status = context.pointee.thread.files.finish(token, file) { return status }
        context.fault(.executor, "executor: the host could not write a builder's temporary file")
    }
}
