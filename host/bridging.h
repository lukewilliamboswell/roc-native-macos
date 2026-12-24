// The generated Roc ABI and the worker runtime's C interface. Swift imports
// them as the module RocABI (module.modulemap).
#ifndef ROC_NATIVE_MACOS_BRIDGING_H
#define ROC_NATIVE_MACOS_BRIDGING_H

#include "roc_swift_abi.h"
#include "zig/include/crash.h"
#include "zig/include/zl.h"
#include <copyfile.h>
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <sys/attr.h>
#include <sys/stat.h>
#include <sys/clonefile.h>
#include <sys/vnode.h>
#include <unistd.h>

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

// One part of a path in an open folder. With O_NOFOLLOW a link would fail as something
// that is no folder.
static inline int roc_folder_open_in(int folder, const char *name) {
    return openat(folder, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC);
}

static inline int roc_file_open_in(int folder, const char *name) {
    return openat(folder, name, O_RDONLY | O_NONBLOCK | O_NOFOLLOW_ANY | O_CLOEXEC);
}

// The next entries of an open folder, as many as fit, or 0 after the last one.
static inline int roc_folder_read(int folder, void *entries, size_t bytes) {
    struct attrlist wanted = {
        .bitmapcount = ATTR_BIT_MAP_COUNT,
        .commonattr = ATTR_CMN_RETURNED_ATTRS | ATTR_CMN_ERROR | ATTR_CMN_NAME | ATTR_CMN_OBJTYPE | ATTR_CMN_FLAGS,
        .fileattr = ATTR_FILE_DATALENGTH,
    };
    return getattrlistbulk(folder, &wanted, entries, bytes, 0);
}

// A new file for writing in an open folder. It refuses to replace anything.
static inline int roc_file_create(int folder, const char *name, mode_t mode) {
    return openat(folder, name, O_CREAT | O_EXCL | O_NOFOLLOW | O_WRONLY | O_CLOEXEC, mode);
}

// Clone an open file into an open folder, without copying its bytes, and
// open the clone. The clone takes the file's permissions, so they are set
// anew. Fails where the volumes differ or cannot clone, and leaves nothing.
static inline int roc_file_clone(int file, int folder, const char *name, mode_t mode) {
    if (fclonefileat(file, folder, name, CLONE_NOFOLLOW | CLONE_NOOWNERCOPY) != 0) return -1;
    int clone = openat(folder, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
    if (clone >= 0 && fchmod(clone, mode) == 0) return clone;
    if (clone >= 0) close(clone);
    unlinkat(folder, name, 0);
    return -1;
}

// Copy a file's extended attributes to another open file, and nothing else.
// They include the quarantine mark of a download.
static inline int roc_file_copy_attributes(int from, int to) {
    return fcopyfile(from, to, NULL, COPYFILE_XATTR);
}

// A pipe between the app and a program. No other program gets an end of it: macOS has
// no call that makes a pipe with the flag, so the host's one start closes what it doesn't give,
// also between these lines (POSIX_SPAWN_CLOEXEC_DEFAULT in ChildProcess.start). The
// host's end never waits, and a write to a program that is gone sends no signal.
static inline int roc_program_pipe(int ends[2], int host) {
    if (pipe(ends) != 0) return -1;
    fcntl(ends[0], F_SETFD, FD_CLOEXEC);
    fcntl(ends[1], F_SETFD, FD_CLOEXEC);
    fcntl(ends[host], F_SETFL, O_NONBLOCK);
    if (host == 1) fcntl(ends[host], F_SETNOSIGPIPE, 1);
    return 0;
}

// An app that another one started with SIGCHLD ignored would never hear how its
// programs ended.
static inline void roc_programs_begin(void) {
    struct sigaction action = { .sa_handler = SIG_DFL };
    sigaction(SIGCHLD, &action, NULL);
}

// Open a folder of the user's, without a lock. The path can lead through links.
static inline int roc_folder_open(const char *path) {
    return openat(AT_FDCWD, path, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
}

// Open a folder with a shared lock, which the system releases when the
// descriptor closes or the process ends. Waits while another process has it
// alone. Resolving symbolic links in the parents is allowed, as a user can
// keep Application Support on another volume.
static inline int roc_directory_open_with(int folder, const char *path, int flags) {
    flags |= O_RDONLY | O_DIRECTORY | O_CLOEXEC;
    int opened = openat(folder, path, flags | O_SHLOCK);
    if (opened < 0 && (errno == ENOTSUP || errno == EOPNOTSUPP)) opened = openat(folder, path, flags);
    return opened;
}

static inline int roc_directory_open(const char *path) {
    return roc_directory_open_with(AT_FDCWD, path, 0);
}

// The same for a folder in an open one. A link in its place is refused.
static inline int roc_directory_open_in(int folder, const char *name) {
    return roc_directory_open_with(folder, name, O_NOFOLLOW_ANY);
}

// Open a folder that nobody else has open with a lock, or fail at once.
static inline int roc_directory_open_alone(const char *path) {
    return openat(AT_FDCWD, path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_EXLOCK | O_NONBLOCK);
}

static inline int roc_directory_open_alone_in(int folder, const char *name) {
    return openat(folder, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC | O_EXLOCK | O_NONBLOCK);
}

// Whether a volume answered that it has no such request. Any other error is
// a failure to flush.
static inline int roc_flush_unsupported(int error) {
    return error == ENOTSUP || error == EOPNOTSUPP || error == ENOTTY || error == EINVAL;
}

// Flush a file or a directory past the drive's own cache. Volumes that
// cannot, such as some network ones, get fsync.
static inline int roc_file_flush(int descriptor) {
    if (fcntl(descriptor, F_FULLFSYNC) == 0) return 0;
    return roc_flush_unsupported(errno) ? fsync(descriptor) : -1;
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
