"""Run the tool's specs on a program that loses drags, which macOS does too rarely to test."""
from os import environ, pathsep
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory

COMPILER = """#!/usr/bin/env python3
from pathlib import Path
import subprocess
import sys

for arg in sys.argv:
    if arg.startswith("--output="):
        source = Path(__file__).with_name("app.c")
        subprocess.run(["cc", source, "-o", arg.removeprefix("--output=")], check=True)
"""

# The width in a spec's steps says which spec runs, and so what the app does.
APP = r"""
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
int main(void) {
    char line[256], ran[32];
    int width = 0;
    while (fgets(line, sizeof line, stdin)) {
        char *at = strstr(line, "window-size\t");
        if (at) sscanf(at + 12, "%d", &width);
    }
    snprintf(ran, sizeof ran, "ran-%d", width);
    int again = access(ran, F_OK) == 0;
    fclose(fopen(ran, "w"));
    FILE *log = fopen("log", "a");
    fprintf(log, "%d ", width);
    fclose(log);
    const char *observe = getenv("ROC_HOST_OBSERVE"), *to = observe ? strstr(observe, "to=") : 0;
    if (to) {
        FILE *capture = fopen(to + 3, "w");
        fputs(again ? "second" : "first", capture);
        fclose(capture);
        fprintf(stderr, "roc-native-macos: observatory capture saved\n  file          %s\n"
                        "  recorded      0.1 s\n  status        complete\n", to + 3);
    }
    if (width == 602 || (width == 601 && !again)) { puts("@1 lost-drag the window stopped"); return 1; }
    if (width == 604) { puts("@1 fail the window stopped"); return 1; }
    puts("@done");
    return 0;
}
"""


def main():
    launcher = Path(sys.argv[1]).resolve()
    with TemporaryDirectory(prefix="lost-drag-", dir=Path.cwd() / "build") as tmp:
        work = Path(tmp).resolve()
        (work / "app.c").write_text(APP)
        (work / "roc").write_text(COMPILER)
        (work / "roc").chmod(0o755)
        project = work / "app"
        (project / "src").mkdir(parents=True)
        (project / "src/main.roc").write_text("# The controlled compiler does not read this.\n")
        specs = project / "tests/specs"
        specs.mkdir(parents=True)
        for name, width in (("a-once", 601), ("b-always", 602), ("c-quiet", 603), ("d-fails", 604)):
            (specs / f"{name}.scm").write_text(f'(test "{name}" (steps (window-size {width} 300)))\n')
        env = {**environ, "PATH": f"{work}{pathsep}{environ['PATH']}"}

        def test(*names):
            for old in [project / "log", *project.glob("ran-*")]:
                old.unlink(missing_ok=True)
            ran = subprocess.run([launcher, "test", "--skip-expects", *names], cwd=project, env=env,
                                 capture_output=True, text=True, timeout=20)
            words = [line.split(":")[0] for line in ran.stdout.splitlines()
                     if line.split(" ")[0] in ("LOST", "PASS", "FAIL")]
            log = project / "log"
            return ran, words, log.read_text().split() if log.exists() else []

        def spec(word, name):
            return f"{word} tests/specs/{name}.scm"

        ran, words, starts = test("a-once", "c-quiet")
        assert starts == ["601", "603", "601"], ran
        assert words == [spec("LOST", "a-once"), spec("PASS", "c-quiet"), spec("PASS", "a-once")], ran
        assert ran.returncode == 0 and "All 2 passed." in ran.stdout, ran

        ran, words, starts = test("b-always", "c-quiet", "d-fails")
        assert starts == ["602", "603", "604", "602"], ran
        assert words == [spec("LOST", "b-always"), spec("PASS", "c-quiet"), spec("FAIL", "d-fails"),
                         spec("FAIL", "b-always")], ran
        assert ran.returncode != 0 and ran.stdout.count("Ran once more") == 1, ran

        ran, words, starts = test("--observe", "b-always")
        kept = project / ".macos/specs/b-always"
        assert starts == ["602", "602"] and "observatory-first.db" in ran.stdout, ran
        assert (kept / "observatory-first.db").read_text() == "first", ran
        assert (kept / "observatory.db").read_text() == "second", ran
    print("A spec whose drag macOS lost runs once more, after the others.")


main()
