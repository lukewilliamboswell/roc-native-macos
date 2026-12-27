// The report of a signal in a program without the worker runtime, as an app without
// workers is. That it links shows that the report needs nothing else.
#include "crash.h"

#include <signal.h>
#include <stdio.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>

__attribute__((noinline)) void bad_store(volatile int *place) { *place = 1; }

int main(void) {
    int ends[2], status;
    if (pipe(ends) != 0) return 1;
    const pid_t child = fork();
    if (child < 0) return 1;
    if (child == 0) {
        dup2(ends[1], STDERR_FILENO);
        crash_report_signals();
        bad_store((volatile int *)8);
        _exit(0);
    }
    close(ends[1]);
    static char said[8192];
    size_t length = 0;
    for (ssize_t more; length + 1 < sizeof said && (more = read(ends[0], said + length, sizeof said - 1 - length)) > 0;) length += (size_t)more;
    const char *first = "roc-native-macos: the app stopped on signal 11 at the address 0x8 on the main thread\n  0 app _bad_store + ";
    if (waitpid(child, &status, 0) != child || !WIFSIGNALED(status) || WTERMSIG(status) != SIGSEGV || strncmp(said, first, strlen(first)) != 0) {
        fprintf(stderr, "The child ended with %d and said:\n%s", status, said);
        return 1;
    }
    puts("the report without the worker runtime");
    return 0;
}
