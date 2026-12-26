import HostCore
import RocABI

/// The hosted function of platform/ProgressHost.roc. It never waits.
extension RocHosted {
    static func progressHostReport(_ done: UInt64, _ total: UInt64, _ known: UInt8) -> UInt8 {
        guard WorkerContext.task() != nil else { return WorkerAnswer.wrongContext }
        let context = WorkerContext.job("Worker.report_progress!")
        return context.pointee.thread.report(ProgressReport(done: done, total: known == 0 ? nil : total),
                                             at: context.pointee.system.time)
    }
}
