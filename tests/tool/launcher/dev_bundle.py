"""Exercise macos dev --bundle through the tool with a scripted compiler and child."""

import json
import os
from pathlib import Path
import platform
import plistlib
import stat
import subprocess
import sys
import tempfile
from threading import Event, Thread


compiler = r'''
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import time

args = sys.argv[1:]
if args[-1:] == ["../src/main.roc"]:
    assert os.environ["ROC_HOST_OBSERVE"] == os.environ["TEST_OBSERVE"]
    print("Checked bare dev environment")
    sys.exit(0)
target = os.environ["TEST_TARGET"]
output = Path(next(arg.removeprefix("--output=") for arg in args if arg.startswith("--output=")))
assert args == ["build", "src/main.roc", f"--target={target}", f"--output={output}",
                "--opt=dev", "--replace-dep",
                str(Path("src/declared/main.roc").absolute()),
                str(Path("replacement platform/main.roc").absolute())], args
assert output.is_relative_to(".macos/dev") and "Contents" not in output.parts, output
log = Path("compiler.log")
count = len(log.read_text().splitlines()) if log.exists() else 0
with log.open("a") as stream:
    print(Path("config/selected/value.txt").read_text(), file=stream)
plan = json.loads(os.environ["TEST_BUILDS"])
label, succeeds = plan[count]
if label == "interrupt":
    os.kill(os.getppid(), signal.SIGINT)
    time.sleep(10)
source = f"""import json
import os
from pathlib import Path
import signal
import sys

log = Path("launch.log")
count = len(log.read_text().splitlines()) if log.exists() else 0
with log.open("a") as stream:
    resource = Path(sys.argv[1]).parent.parent / "Resources/assets/story.txt"
    print({label!r} + ":" + resource.read_text(), file=stream)
if count == 0:
    print(input())
    Path("assets/story.txt").write_text("edited")
    Path("config/dev-local/value.txt").write_text("edited")
    if os.environ["TEST_RELOAD_NAME"]:
        metadata = Path("macos.json")
        fields = json.loads(metadata.read_text())
        fields["name"] = os.environ["TEST_RELOAD_NAME"]
        metadata.write_text(json.dumps(fields))
assert os.environ["ROC_HOST_OBSERVE"] == os.environ["TEST_OBSERVE"]
code = json.loads(os.environ["TEST_EXITS"])[count]
if code < 0:
    os.kill(os.getpid(), -code)
sys.exit(code)
"""
# A real program, whose header the tool can stamp, runs the child in Python.
subprocess.run(["cc", "-x", "c", "-", "-o", output], check=True, text=True, input=f"""
#include <unistd.h>
int main(int count, char **args) {{
    char *python = {json.dumps(sys.executable)};
    char *child[] = {{python, "-c", {json.dumps(source)}, args[0], 0}};
    execv(python, child);
    return 126;
}}
""")
if not succeeds:
    print("compiler rejected the staged build", file=sys.stderr)
    sys.exit(7)
'''


def check(tool, root):
    project = root / "project with spaces"
    project.mkdir()
    shim = root / "compiler"
    shim.mkdir()
    roc = shim / "roc"
    roc.write_text(f"#!{sys.executable}\n{compiler}")
    roc.chmod(0o755)
    flags = [
        "dev", "--config", "dev-local", "--bundle", "--platform", "replacement platform/main.roc",
        "--version", "2.3.4", "--observe=lossless,to=run log.db",
    ]

    def run(builds=None, exits=None, *, name="Development App", rename_to="",
            args=flags, inherited=None, expected="lossless,to=run log.db"):
        env = os.environ | {
            "PATH": str(shim) + os.pathsep + os.environ["PATH"],
            "TEST_TARGET": {"arm64": "arm64mac", "x86_64": "x64mac"}.get(platform.machine(), ""),
            "TEST_BUILDS": json.dumps(builds),
            "TEST_EXITS": json.dumps(exits),
            "TEST_RELOAD_NAME": rename_to,
            "TEST_OBSERVE": expected,
        }
        if inherited is None:
            env.pop("ROC_HOST_OBSERVE", None)
        else:
            env["ROC_HOST_OBSERVE"] = inherited
        metadata = ["--name", name] if name is not None else []
        return subprocess.run([tool, *args, *metadata], cwd=project, env=env, text=True,
                              input="inherited stdin\n", capture_output=True, timeout=30)

    if sys.platform != "darwin":
        refused = run()
        assert refused.returncode == 1 and "dev --bundle runs only on a Mac" in refused.stderr, refused
        assert not (project / ".macos").exists()
        return

    for directory in ("src", "assets", "config/dev", "config/dev-local", "Development App.app"):
        (project / directory).mkdir(parents=True)
    (project / "src/main.roc").write_text('app [main!] { ui: platform "declared/main.roc" }\n')
    (project / "macos.json").write_text('{"name":"From file","id":"org.example.development"}\n')
    (project / "assets/story.txt").write_text("original")
    readonly = project / "assets/locked"
    readonly.mkdir()
    (readonly / "content").write_text("readable")
    readonly.chmod(0o555)
    (project / "config/dev/value.txt").write_text("default")
    (project / "config/dev-local/value.txt").write_text("selected")
    public = project / "Development App.app/untouched"
    public.write_text("existing build")
    dev = project / ".macos/dev"
    bundle = dev / "Development App.app"
    generations = dev / ".generations" / bundle.name

    def published():
        assert set(dev.iterdir()) == {bundle, dev / ".generations"}
        link = bundle.readlink()
        assert not link.is_absolute()
        assert bundle.resolve().parent.parent == generations
        assert bundle.resolve().name == bundle.name
        assert (bundle / "Contents/Resources/assets/locked/content").read_text() == "readable"
        assert 1 <= len(list(generations.iterdir())) <= 2
        return link

    failed = run([("bad", False)], [])
    assert failed.returncode == 1 and "compiler rejected the staged build" in failed.stderr, failed
    assert not bundle.exists() and not (project / "launch.log").exists()
    assert not list(dev.iterdir()), list(dev.iterdir())
    (project / "compiler.log").unlink()

    # The next build fails after writing an executable. The old program and its
    # old resources run again, then exit 82 to request a successful replacement.
    relaunched = run([("first", True), ("bad", False), ("last", True)], [82, 82, 17])
    assert relaunched.returncode == 17, relaunched
    assert "Relaunching the last successful build" in relaunched.stderr, relaunched
    assert "inherited stdin\n" in relaunched.stdout, relaunched
    assert (project / "compiler.log").read_text().splitlines() == ["selected", "edited", "edited"]
    assert (project / "launch.log").read_text().splitlines() == [
        "first:original", "first:original", "last:edited",
    ]
    published()
    assert public.read_text() == "existing build"
    plist = plistlib.loads((bundle / "Contents/Info.plist").read_bytes())
    assert plist["RocDevelopmentVariables"] is True
    assert plist["CFBundleIdentifier"] == "org.example.development"
    assert plist["CFBundleShortVersionString"] == "2.3.4"
    assert plist["CFBundleName"] == "Development App"

    (project / "compiler.log").unlink()
    (project / "launch.log").unlink()
    old_link = published()
    terminated = run([("signal", True)], [-15])
    assert terminated.returncode == 143 and "stopped on signal 15" in terminated.stderr, terminated
    assert published() != old_link
    assert (dev / old_link / "Contents/Info.plist").is_file()
    assert len(list(generations.iterdir())) == 2
    previous = (bundle / "Contents/MacOS/project-with-spaces").read_bytes()
    previous_link = published()

    (project / "compiler.log").unlink()
    (project / "launch.log").unlink()
    failed_again = run([("bad", False)], [])
    assert failed_again.returncode == 1 and not (project / "launch.log").exists(), failed_again
    assert (bundle / "Contents/MacOS/project-with-spaces").read_bytes() == previous
    assert published() == previous_link

    (project / "compiler.log").unlink()
    interrupted = run([("first", True), ("interrupt", False)], [82])
    assert interrupted.returncode == 130 and "session was interrupted" in interrupted.stderr, interrupted
    assert (project / "launch.log").read_text().splitlines() == ["first:edited"]
    published()

    # Sample the directory entry itself while several generations replace it.
    # Darwin can return EINVAL when following a concurrently renamed symlink,
    # even when both link targets exist for the entire test.
    (project / "compiler.log").unlink()
    (project / "launch.log").unlink()
    ready, done = Event(), Event()
    observations = []

    def observe():
        while not done.is_set():
            try:
                assert stat.S_ISLNK(bundle.lstat().st_mode)
            except (OSError, AssertionError) as error:
                observations.append(error)
                ready.set()
                return
            ready.set()

    reader = Thread(target=observe)
    reader.start()
    try:
        assert ready.wait(timeout=3)
        replacements = run([(str(number), True) for number in range(8)], [82] * 7 + [0])
    finally:
        done.set()
        reader.join(timeout=3)
    assert replacements.returncode == 0, replacements
    assert not observations, observations
    assert published() != previous_link
    assert len(list(generations.iterdir())) == 2
    assert readonly.stat().st_mode & 0o777 == 0o555

    # Refuse both a real bundle directory and a symlink to an unrelated path.
    old_link = published()
    bundle.unlink()
    foreign = root / "foreign.app"
    foreign.mkdir()
    (foreign / "keep").write_text("foreign")
    for linked in (False, True):
        (project / "compiler.log").unlink(missing_ok=True)
        if linked:
            bundle.symlink_to(foreign)
        else:
            bundle.mkdir()
            (bundle / "keep").write_text("foreign")
        refused = run([("foreign", True)], [])
        assert refused.returncode == 1 and "can only replace its own outputs" in refused.stderr, refused
        assert (bundle / "keep").read_text() == "foreign"
        assert bundle.is_symlink() == linked
        if linked:
            bundle.unlink()
        else:
            (bundle / "keep").unlink()
            bundle.rmdir()
    bundle.symlink_to(old_link)

    # An unrelated entry inside the generation namespace must not be cleaned.
    unknown = generations / "0"
    unknown.symlink_to(foreign)
    unrelated = generations / "1"
    preserved = unrelated / bundle.name
    preserved.mkdir(parents=True)
    (preserved / "keep").write_text("also foreign")
    marker = foreign / "marker"
    marker.write_text("roc-native-macos dev 1\n")
    (unrelated / ".macos-dev-generation").symlink_to(marker)
    (project / "compiler.log").unlink(missing_ok=True)
    (project / "launch.log").unlink()
    completed = run([("next", True)], [0])
    assert completed.returncode == 0, completed
    assert (unknown / "keep").read_text() == "foreign"
    assert (preserved / "keep").read_text() == "also foreign"
    assert marker.read_text() == "roc-native-macos dev 1\n"
    assert len(list(generations.iterdir())) == 4

    def clear_loop_logs():
        for name in ("compiler.log", "launch.log"):
            (project / name).unlink(missing_ok=True)

    # Probe the actual filesystem rather than implementing its name rules in
    # the test. An author can change just the spelling in macos.json.
    for original, edited in (("My App", "My app"), ("Café", "Cafe\u0301")):
        probe = root / original
        probe.mkdir()
        supported = (root / edited).is_dir()
        probe.rmdir()
        if not supported:
            print(f"Skipped equivalent-name check for {original!r} and {edited!r} on this filesystem.")
            continue

        clear_loop_logs()
        metadata = project / "macos.json"
        fields = {"id": "org.example.development", "name": original}
        metadata.write_text(json.dumps(fields))
        renamed = run([("original", True), ("renamed", True)], [82, 0], name=None, rename_to=edited)
        assert renamed.returncode == 0 and "Relaunching the last successful build" not in renamed.stderr, renamed
        assert (project / "launch.log").read_text().splitlines() == ["original:edited", "renamed:edited"]

        changed = dev / f"{edited}.app"
        current = (dev / changed.readlink()).parent
        retained = set(current.parent.iterdir()) - {current}
        assert len(retained) == 1
        previous = next(iter(retained))
        assert plistlib.loads((previous / f"{original}.app/Contents/Info.plist").read_bytes())["CFBundleName"] == original
        assert plistlib.loads((changed / "Contents/Info.plist").read_bytes())["CFBundleName"] == edited

        # A fresh session using the first spelling must launch, preserve its
        # immediate predecessor, and prune the generation with the old spelling.
        clear_loop_logs()
        again = run([("again", True)], [0], name=original)
        assert again.returncode == 0, again
        assert (project / "launch.log").read_text().splitlines() == ["again:edited"]
        assert not previous.exists() and current.exists()
        assert len(list(current.parent.iterdir())) == 2
        assert plistlib.loads((changed / "Contents/Info.plist").read_bytes())["CFBundleName"] == original

    # Even a tool-owned generation is foreign when it belongs to another name.
    clear_loop_logs()
    sibling = dev / "Sibling.app"
    sibling_run = run([("sibling", True)], [0], name="Sibling")
    assert sibling_run.returncode == 0, sibling_run
    old_link = bundle.readlink()
    sibling_link = sibling.readlink()
    bundle.unlink()
    bundle.symlink_to(sibling_link)
    clear_loop_logs()
    refused = run([("foreign", True)], [])
    assert refused.returncode == 1 and "can only replace its own outputs" in refused.stderr, refused
    assert bundle.readlink() == sibling_link and sibling.readlink() == sibling_link
    assert not (project / "launch.log").exists()
    bundle.unlink()
    bundle.symlink_to(old_link)

    for inherited, explicit, expected in [
        (None, [], "sentry,to=none"),
        ("", [], ""),
        ("summary", [], "summary"),
        ("summary", ["--observe=signposts,to=none"], "signposts,to=none"),
    ]:
        clear_loop_logs()
        bare = run(args=["dev", *explicit], name=None, inherited=inherited, expected=expected)
        assert bare.returncode == 0 and "Checked bare dev environment" in bare.stdout, bare
        packaged = run([("checked", True)], [0], args=flags[:-1] + explicit, inherited=inherited, expected=expected)
        assert packaged.returncode == 0, packaged
    assert not (project / ".macos/observatory").exists()

    lock = dev / ".session.lock"
    lock.mkdir()
    blocked = run()
    assert blocked.returncode == 1 and "Another dev --bundle session" in blocked.stderr, blocked
    assert list(lock.iterdir()) == []
    assert readonly.stat().st_mode & 0o777 == 0o555
    readonly.chmod(0o755)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="macos-dev-bundle-") as temp:
        root = Path(temp).resolve()
        if len(sys.argv) > 1:
            tool = Path(sys.argv[1]).resolve()
        else:
            tool = root / "macos"
            subprocess.run(["roc", "build", "--opt=dev", "cli/main.roc", f"--output={tool}"], check=True)
        check(tool, root)
