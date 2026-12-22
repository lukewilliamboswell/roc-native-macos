import Foundation

package enum OpenFiles {
    /// Each file that the app holds and each connection keeps a descriptor
    /// open, and macOS starts an app with room for 256. Raise that to the most
    /// that one process can have (OPEN_MAX in <sys/syslimits.h>), which leaves
    /// room beside a full handle table. A refusal leaves the limit as it was.
    package static func raiseLimit() {
        var limit = rlimit()
        guard getrlimit(RLIMIT_NOFILE, &limit) == 0 else { return }
        limit.rlim_cur = max(limit.rlim_cur, min(rlim_t(OPEN_MAX), limit.rlim_max))
        setrlimit(RLIMIT_NOFILE, &limit)
    }
}
