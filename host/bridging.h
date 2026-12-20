// Swift imports the generated Roc ABI and the worker runtime's C interface.
// The AppKit-free core is type-checked with the Roc ABI alone.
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
// reject a path replaced with a FIFO without waiting for a writer.
static inline int roc_file_open_read(const char *path) {
    return openat(AT_FDCWD, path, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
}

#endif
