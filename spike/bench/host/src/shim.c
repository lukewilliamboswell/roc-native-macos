// The C parts of the bench host: the guarded call (Zig cannot call a
// function that returns twice), the baseline's threads and gates, and a few
// system facts that are shorter to ask for in C.
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <mach/mach.h>
#include <mach/mach_time.h>
#include <mach-o/dyld.h>
#include <mach-o/getsect.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <pthread.h>
#include <pthread/qos.h>
#include <setjmp.h>
#include <signal.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <sys/socket.h>
#include <sys/sysctl.h>
#include <time.h>
#include <unistd.h>

uint64_t roc_job(uint64_t kind, uint64_t arg);

// As host/roc_swift_abi.h's roc_guarded_<symbol>: a jump point, then the
// call. `in_call` is set and cleared inside this frame, so a stop signal
// that sees it set always finds the jump point's frame alive.
__attribute__((noinline)) bool spike_guarded_job(jmp_buf *jump, volatile bool *in_call, uint64_t *out, uint64_t kind, uint64_t arg) {
    if (_setjmp(*jump) != 0) {
        *in_call = false;
        return false;
    }
    *in_call = true;
    uint64_t answer = roc_job(kind, arg);
    *in_call = false;
    *out = answer;
    return true;
}

_Noreturn void spike_unwind(jmp_buf *jump) { _longjmp(*jump, 1); }

size_t spike_jmp_buf_size(void) { return sizeof(jmp_buf); }

// The process's physical footprint, as Activity Monitor's "Memory" counts it.
uint64_t spike_footprint(void) {
    task_vm_info_data_t info;
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &count) != KERN_SUCCESS) return 0;
    return info.phys_footprint;
}

uint64_t spike_virtual(void) {
    mach_task_basic_info_data_t info;
    mach_msg_type_number_t count = MACH_TASK_BASIC_INFO_COUNT;
    if (task_info(mach_task_self(), MACH_TASK_BASIC_INFO, (task_info_t)&info, &count) != KERN_SUCCESS) return 0;
    return info.virtual_size;
}

uint64_t spike_now_ns(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW); }

uint64_t spike_tid(void) {
    uint64_t tid = 0;
    pthread_threadid_np(NULL, &tid);
    return tid;
}

uintptr_t spike_self(void) { return (uintptr_t)pthread_self(); }

int spike_kill(uintptr_t thread, int sig) { return pthread_kill((pthread_t)thread, sig); }

uint64_t spike_cores(void) {
    int n = 0;
    size_t len = sizeof n;
    if (sysctlbyname("hw.activecpu", &n, &len, NULL, 0) != 0) return 1;
    return (uint64_t)n;
}

int64_t spike_sysctl_int(const char *name) {
    int n = 0;
    size_t len = sizeof n;
    if (sysctlbyname(name, &n, &len, NULL, 0) != 0) return -1;
    return n;
}

// The open-file limit now in force; with `want`, set to it first (0: only read).
uint64_t spike_nofile(uint64_t want) {
    struct rlimit limit;
    if (getrlimit(RLIMIT_NOFILE, &limit) != 0) return 0;
    rlim_t next = want;
    if (limit.rlim_max != RLIM_INFINITY && next > limit.rlim_max) next = limit.rlim_max;
    if (want != 0 && next != limit.rlim_cur) {
        limit.rlim_cur = next;
        setrlimit(RLIMIT_NOFILE, &limit);
        getrlimit(RLIMIT_NOFILE, &limit);
    }
    return limit.rlim_cur;
}

// The page's thread is the app's main thread, which macOS runs at the
// user-interactive class; the heartbeat that plays it asks for the same.
void spike_interactive(void) { pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0); }

// How many descriptors the process has open, by asking for each.
uint64_t spike_open_files(void) {
    struct rlimit limit;
    if (getrlimit(RLIMIT_NOFILE, &limit) != 0) return 0;
    uint64_t open = 0;
    for (rlim_t fd = 0; fd < limit.rlim_cur; fd++) {
        if (fcntl((int)fd, F_GETFD) != -1) open++;
    }
    return open;
}

// The stop signal: not deferred while its handler runs, since the handler
// leaves by _longjmp and never returns to unblock it; and not on the
// alternate stack, so the jump leaves no alternate-stack state behind.
void spike_install_stop(void (*handler)(int)) {
    struct sigaction action;
    memset(&action, 0, sizeof action);
    action.sa_handler = handler;
    action.sa_flags = SA_NODEFER;
    sigemptyset(&action.sa_mask);
    sigaction(SIGUSR1, &action, NULL);
    signal(SIGPIPE, SIG_IGN);
}

int spike_sigusr1(void) { return SIGUSR1; }

// ---------------------------------------------------------------- threads

int spike_thread_start(uintptr_t *out, size_t stack_bytes, void *(*body)(void *), void *arg) {
    pthread_attr_t attr;
    pthread_attr_init(&attr);
    if (stack_bytes) pthread_attr_setstacksize(&attr, stack_bytes);
    pthread_t thread;
    int failed = pthread_create(&thread, &attr, body, arg);
    pthread_attr_destroy(&attr);
    if (failed) return failed;
    *out = (uintptr_t)thread;
    return 0;
}

void spike_thread_join(uintptr_t thread) { pthread_join((pthread_t)thread, NULL); }

void spike_sleep_until_ns(uint64_t deadline) {
    // CLOCK_UPTIME_RAW in nanoseconds is mach_absolute_time scaled by the
    // timebase; mach_wait_until takes the unscaled value.
    static mach_timebase_info_data_t base;
    if (base.denom == 0) mach_timebase_info(&base);
    mach_wait_until(deadline * base.denom / base.numer);
}

// ---------------------------------------------------------------- the baseline's gate

// What a job of the baseline waits at: a flag under a mutex and a condition.
typedef struct {
    pthread_mutex_t mutex;
    pthread_cond_t cond;
    int open;
} spike_gate;

size_t spike_gate_size(void) { return sizeof(spike_gate); }

void spike_gate_init(spike_gate *gate) {
    pthread_mutex_init(&gate->mutex, NULL);
    pthread_cond_init(&gate->cond, NULL);
    gate->open = 0;
}

void spike_gate_open(spike_gate *gate) {
    pthread_mutex_lock(&gate->mutex);
    gate->open = 1;
    pthread_cond_broadcast(&gate->cond);
    pthread_mutex_unlock(&gate->mutex);
}

void spike_gate_reset(spike_gate *gate) {
    pthread_mutex_lock(&gate->mutex);
    gate->open = 0;
    pthread_mutex_unlock(&gate->mutex);
}

// Wake the waiters without opening the gate: they look at their stop flags.
void spike_gate_kick(spike_gate *gate) {
    pthread_mutex_lock(&gate->mutex);
    pthread_cond_broadcast(&gate->cond);
    pthread_mutex_unlock(&gate->mutex);
}

// 1 the gate opened, 0 the deadline passed (0: none), 2 the job was stopped.
// With `take`, an open gate is closed again by the waiter it lets through.
int spike_gate_wait(spike_gate *gate, uint64_t deadline_ns, volatile bool *stop, int take) {
    int result = 1;
    pthread_mutex_lock(&gate->mutex);
    while (!gate->open) {
        if (*stop) { result = 2; break; }
        if (deadline_ns == 0) {
            pthread_cond_wait(&gate->cond, &gate->mutex);
        } else {
            uint64_t now = spike_now_ns();
            if (now >= deadline_ns) { result = 0; break; }
            struct timespec ts = {.tv_sec = (time_t)((deadline_ns - now) / 1000000000ull), .tv_nsec = (long)((deadline_ns - now) % 1000000000ull)};
            pthread_cond_timedwait_relative_np(&gate->cond, &gate->mutex, &ts);
        }
    }
    if (result == 1 && take) gate->open = 0;
    pthread_mutex_unlock(&gate->mutex);
    return result;
}

// ---------------------------------------------------------------- loopback

// A listening socket on 127.0.0.1; answers its descriptor and port.
int spike_listen(uint16_t *port) {
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) return -1;
    struct sockaddr_in addr;
    memset(&addr, 0, sizeof addr);
    addr.sin_family = AF_INET;
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    addr.sin_port = 0;
    if (bind(fd, (struct sockaddr *)&addr, sizeof addr) != 0 || listen(fd, 1024) != 0) {
        close(fd);
        return -1;
    }
    socklen_t len = sizeof addr;
    getsockname(fd, (struct sockaddr *)&addr, &len);
    *port = ntohs(addr.sin_port);
    return fd;
}

// Accept one connection, blocking; -1 when the listener is closed, -2 when
// the process has no descriptor left for it.
int spike_accept(int listener) {
    for (;;) {
        int fd = accept(listener, NULL, NULL);
        if (fd >= 0) return fd;
        if (errno == EINTR || errno == ECONNABORTED) continue;
        if (errno == EMFILE || errno == ENFILE) return -2;
        return -1;
    }
}

// A blocking connection to the listener, for the baseline; negative errno
// when it fails.
int spike_connect(uint16_t port) {
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) return -errno;
    struct sockaddr_in addr;
    memset(&addr, 0, sizeof addr);
    addr.sin_family = AF_INET;
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    addr.sin_port = htons(port);
    if (connect(fd, (struct sockaddr *)&addr, sizeof addr) != 0) {
        int failed = errno;
        close(fd);
        return -failed;
    }
    return fd;
}

// A call the compiler cannot see through, so that a timed loop's body is
// done again on every turn.
__attribute__((noinline)) void spike_barrier(void) { __asm__ volatile(""); }

// Close with a reset, so that the connection's port is free at once and
// not held for the 30 seconds of TIME_WAIT: the bench reuses the 16,384
// ephemeral ports run after run.
void spike_linger0(int fd) {
    struct linger now = {.l_onoff = 1, .l_linger = 0};
    setsockopt(fd, SOL_SOCKET, SO_LINGER, &now, sizeof now);
}

// ---------------------------------------------------------------- preemption

// The preempt signal (SIGUSR2). Its handler gets the interrupted program
// counter. Not deferred while the handler runs: the handler may switch to
// another coroutine and only return, perhaps on another thread, when the
// job is resumed, and the thread it left must still take the signal. Not on
// the alternate stack: the frame the kernel pushed has to stay on the job's
// own stack while the job is away.
static void (*preempt_handler)(uintptr_t pc, void *context);

static void on_preempt(int sig, siginfo_t *info, void *raw) {
    (void)sig;
    (void)info;
    ucontext_t *context = raw;
#if defined(__aarch64__)
    uintptr_t pc = (uintptr_t)__darwin_arm_thread_state64_get_pc(context->uc_mcontext->__ss);
#else
    uintptr_t pc = (uintptr_t)context->uc_mcontext->__ss.__rip;
#endif
    preempt_handler(pc, context);
}

void spike_install_preempt(void (*handler)(uintptr_t pc, void *context)) {
    preempt_handler = handler;
    struct sigaction action;
    memset(&action, 0, sizeof action);
    action.sa_sigaction = on_preempt;
    action.sa_flags = SA_SIGINFO | SA_NODEFER;
    sigemptyset(&action.sa_mask);
    sigaction(SIGUSR2, &action, NULL);
}

int spike_sigusr2(void) { return SIGUSR2; }

// The kernel refuses to return from a signal on another thread than the one
// it delivered the signal to (_sigtramp traps when sigreturn comes back). So
// a job that was preempted in a signal frame and resumed on another thread
// cannot return through that frame. It takes a second signal on the thread
// it is on now, and that signal's handler copies the registers the first
// frame saved over its own: returning from the second signal then puts the
// job back where the first one interrupted it. Both frames are below the
// stack pointer it goes back to, and are simply left.
void spike_copy_context(void *to, const void *from) {
    ucontext_t *target = to;
    const ucontext_t *source = from;
    memcpy(target->uc_mcontext, source->uc_mcontext, source->uc_mcsize < target->uc_mcsize ? source->uc_mcsize : target->uc_mcsize);
}

_Noreturn void spike_raise_preempt(void) {
    pthread_kill(pthread_self(), SIGUSR2);
    // The signal is taken before pthread_kill returns; if it ever were not,
    // it is taken here.
    for (volatile uint64_t spin = 0;; spin++) {}
}

// Where the program's code ends: the end of __TEXT,__text of the main image.
uintptr_t spike_text_end(void) {
    unsigned long size = 0;
    uint8_t *start = getsectiondata((const struct mach_header_64 *)_dyld_get_image_header(0), "__TEXT", "__text", &size);
    return (uintptr_t)start + size;
}

// Roc's code when the dev backend built it (`roc build --opt=dev`): a segment
// of its own, __ROC_TEXT,__text. 0 when the program has none, which is an
// LLVM build (--opt=speed or size): there Roc's code follows the host's in
// __TEXT,__text.
uintptr_t spike_roc_segment(uintptr_t *length) {
    unsigned long size = 0;
    uint8_t *start = getsectiondata((const struct mach_header_64 *)_dyld_get_image_header(0), "__ROC_TEXT", "__text", &size);
    *length = start ? size : 0;
    return (uintptr_t)start;
}

// What one signal costs with a handler that does nothing: `count` signals to
// this thread, each taken and returned from before the next. Nanoseconds a
// signal.
double spike_signal_round_trip(uint64_t count) {
    uint64_t start = spike_now_ns();
    pthread_t self = pthread_self();
    for (uint64_t i = 0; i < count; i++) pthread_kill(self, SIGUSR2);
    return (double)(spike_now_ns() - start) / (double)count;
}

// The CPU time this thread has used.
uint64_t spike_thread_cpu_ns(void) { return clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID); }

// A signal to this thread while its stack pointer is `gap` bytes above
// `limit`, the lowest committed byte of its stack: the kernel must push the
// signal frame below it. Returns when the handler has returned.
__attribute__((noinline)) uint64_t spike_signal_at_edge(uintptr_t limit, uintptr_t gap, int sig) {
    volatile char here;
    uintptr_t sp = (uintptr_t)&here;
    if (sp <= limit + gap) return 0;
    volatile char *filler = __builtin_alloca(sp - (limit + gap));
    filler[0] = 1;
    pthread_kill(pthread_self(), sig);
    return (uintptr_t)filler;
}

#if !defined(__aarch64__)
uint64_t spike_canary(uint64_t iterations) { (void)iterations; return 0; }
void spike_canary_end(void) {}
#endif

// The last function of the host's code: Roc's own code is linked after it.
void spike_host_text_end(void) {}
