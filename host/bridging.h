// The generated Roc ABI and the worker runtime's C interface. Swift imports
// them as the module RocABI (module.modulemap).
#ifndef ROC_NATIVE_MACOS_BRIDGING_H
#define ROC_NATIVE_MACOS_BRIDGING_H

#include "roc_swift_abi.h"
#include "zig/include/zl.h"
#include <fcntl.h>

// Import a fixed-arity call to POSIX openat. This keeps the variadic C
// entry point in libSystem and needs no Swift Darwin overlay.
// Darwin's O_NOFOLLOW_ANY includes the final O_NOFOLLOW check and also
// checks each parent. Asking for both flags fails with EINVAL.
static inline int roc_observe_create(const char *path) {
    return openat(AT_FDCWD, path, O_CREAT | O_EXCL | O_NOFOLLOW_ANY | O_RDWR | O_CLOEXEC, 0600);
}

// Use the same fixed-arity bridge for a reader. O_NONBLOCK lets the reader
// reject a path replaced with a FIFO without waiting for a writer. The
// caller has resolved the path, so a symbolic link at its end is a
// replacement and is refused.
static inline int roc_file_open_read(const char *path) {
    return openat(AT_FDCWD, path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC);
}

// The current path of an open file, in a buffer of MAXPATHLEN bytes.
static inline int roc_file_path(int descriptor, char *path) {
    return fcntl(descriptor, F_GETPATH, path);
}

#if __has_feature(address_sanitizer)
#include <sanitizer/asan_interface.h>
// Address Sanitizer does not know a coroutine's stack, so a jump leaves the
// marks of the frames that it skipped. This clears them, below the caller.
static inline void roc_forget_frames(void) {
    enum { depth = 256 * 1024 };
    __asan_unpoison_memory_region((char *)__builtin_frame_address(0) - depth, depth);
}
#endif

#endif
