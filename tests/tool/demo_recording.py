"""Exercise demo validation and safe replacement through the app author's tool."""

from pathlib import Path
from tempfile import TemporaryDirectory
import os
import shutil
import signal
import subprocess
import sys
import time


def check_diagnostic(app, stderr):
    # The Music starter announces its release config before commands
    # that reach variant selection. Earlier argument errors skip it.
    if (app / "config/release").is_dir():
        stderr = stderr.removeprefix("Using config release\n")
    assert len(stderr.splitlines()) == 1 and stderr.strip(), stderr


def invoke(command, app, *args, code):
    result = subprocess.run(
        [*command, "record", *map(str, args)], cwd=app,
        capture_output=True, text=True, timeout=60,
    )
    assert result.returncode == code, (args, result.stdout, result.stderr)
    if code:
        check_diagnostic(app, result.stderr)
    return result


def preserves_outputs(command, app, spec, directory):
    gif = directory / "demo.gif"
    frame = directory / "frame-0001.png"
    manifest = directory / "frames.txt"
    previous = {gif: b"the previous recording", frame: b"the previous recording",
                manifest: b"frame-0001.png\t100\n"}
    for path, data in previous.items():
        path.write_bytes(data)

    spec.write_text('(test "x" (steps (wait 1)))\n')
    rejected = invoke(command, app, spec, code=2)
    assert "is a test spec" in rejected.stderr and "roc run macos test" in rejected.stderr
    spec.write_text("(demo malformed\n")
    malformed = invoke(command, app, spec, code=1)
    assert "Could not parse the demo" in malformed.stderr

    spec.write_text('(demo "x" (steps (click (button "missing-recording-control"))))\n')
    for width in ("0", "4000"):
        bad_width = invoke(command, app, spec, "--width", width, code=2)
        assert "16 through 3840" in bad_width.stderr
    bad_format = invoke(command, app, spec, "--format", "jpeg", code=2)
    assert "--format" in bad_format.stderr and "jpeg" in bad_format.stderr
    assert all(path.read_bytes() == data for path, data in previous.items())

    lock = directory / ".observe.lock"
    lock.mkdir()
    try:
        held = invoke(command, app, spec, code=1)
        assert "Another spec run holds" in held.stderr
        assert lock.is_dir()
        assert all(path.read_bytes() == data for path, data in previous.items())
    finally:
        lock.rmdir()

    outside = spec.parent / "private"
    outside.mkdir()
    unrelated = outside / "keep.png"
    unrelated.write_bytes(b"unrelated")
    for path in (directory.parent.parent, directory.parent, directory):
        saved = path.with_name(path.name + "-demo-regression")
        path.rename(saved)
        path.symlink_to(outside, target_is_directory=True)
        try:
            failed = invoke(command, app, spec, code=1)
            assert "free of symbolic links" in failed.stderr
            assert list(outside.iterdir()) == [unrelated]
        finally:
            path.unlink()
            saved.rename(path)

    frame.unlink()
    frame.symlink_to(unrelated)
    failed = invoke(command, app, spec, code=1)
    assert "not a regular file" in failed.stderr
    assert frame.is_symlink() and unrelated.read_bytes() == b"unrelated"
    assert gif.read_bytes() == previous[gif] and manifest.read_bytes() == previous[manifest]
    assert not lock.exists()
    frame.unlink()
    frame.write_bytes(previous[frame])

    # An invalid manifest cannot claim arbitrary files as frames.
    manifest.write_bytes(b"keep.txt\t100\n")
    failed = invoke(command, app, spec, code=1)
    assert "recording index" in failed.stderr and "is invalid" in failed.stderr
    assert frame.read_bytes() == previous[frame] and gif.read_bytes() == previous[gif]
    manifest.write_bytes(previous[manifest])

    # A host failure after sampling clears the prior recording and leaves
    # sibling artifacts, including directories with unrelated scratch-like names.
    other_outputs = [directory / "screenshot.png", directory / "observatory.db", directory / "keep.txt"]
    other_outputs.append(directory / ".recording-unrelated" / "keep.txt")
    other_outputs[-1].parent.mkdir()
    for path in other_outputs:
        path.write_bytes(b"keep these bytes")
    failed = invoke(command, app, spec, "--format", "gif", "--width", 16, code=1)
    assert "step 1 failed" in failed.stderr, failed.stderr
    assert not any(path.exists() for path in (gif, frame, manifest, lock))
    assert all(path.read_bytes() == b"keep these bytes" for path in other_outputs)


def interrupted_host(command, app, spec, directory, *, terminal=False):
    spec.write_text('(demo "interrupted capture" (steps (wait 60000)))\n')
    work = app / ".macos"
    with subprocess.Popen(
        [*command, "record", str(spec), "--width", "16"], cwd=app,
        stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, start_new_session=True,
    ) as process:
        try:
            deadline = time.monotonic() + 45
            frame = None
            while process.poll() is None and time.monotonic() < deadline:
                # Recognize the old layout as well, so this probe terminates the
                # actual host and detects its leaked frame on a regression.
                candidates = list(work.glob("demo-run-*/recording/.recording-*/frame-0001.png"))
                candidates += list(directory.glob(".recording-*/frame-0001.png"))
                if candidates:
                    frame = candidates[0]
                    break
                time.sleep(0.02)
            assert frame is not None and (directory / ".observe.lock").is_dir(), "Host produced no sample to interrupt."
            if terminal:
                os.killpg(process.pid, signal.SIGINT)
            else:
                pid = int(frame.parent.name.removeprefix(".recording-"))
                os.kill(pid, signal.SIGKILL)
            out, err = process.communicate(timeout=15)
            assert process.returncode == 1 and "Could not record" in err, (out, err)
            check_diagnostic(app, err)
            assert "Recorded " not in out, (out, err)
            if terminal:
                assert "the run was interrupted" in err, err
        finally:
            if process.poll() is None:
                os.killpg(process.pid, signal.SIGKILL)
                process.communicate()
    assert not frame.exists(), frame
    assert not (directory / ".observe.lock").exists()
    assert not (directory / "demo.gif").exists()
    assert not list(work.glob("demo-run-*"))
    assert (directory / ".recording-unrelated/keep.txt").read_bytes() == b"keep these bytes"
    spec.write_text('(demo "recording after interruption" (steps (wait 150)))\n')
    invoke(command, app, spec, "--width", 16, code=0)
    assert (directory / "demo.gif").read_bytes().startswith(b"GIF89a")


def same_stem(command, app, demo, directory):
    tests = demo.parent / "ordinary"
    tests.mkdir()
    ordinary = tests / demo.name
    args = [*command, "test", "--skip-expects", "--specs", str(tests), demo.stem]

    def test(shot, code=0):
        ordinary.write_text(f'(test "sibling screenshot" (steps (screenshot "{shot}")))\n')
        result = subprocess.run(args, cwd=app, capture_output=True, text=True, timeout=60)
        assert result.returncode == code, (result.stdout, result.stderr)
        return result

    frame = directory / "frame-0001.png"
    manifest = directory / "frames.txt"
    invoke(command, app, demo, "--format", "png", "--width", 16, code=0)
    saved = [path.read_bytes() for path in (frame, manifest)]
    test("sibling")
    assert (directory / "sibling.png").is_file()
    assert [path.read_bytes() for path in (frame, manifest)] == saved

    refused = test("frame-0001", code=1)
    assert "would replace a demo frame" in refused.stdout, refused.stdout
    check_diagnostic(app, refused.stderr)
    assert [path.read_bytes() for path in (frame, manifest)] == saved

    test("sibling")
    sibling = (directory / "sibling.png").read_bytes()
    invoke(command, app, demo, "--width", 16, code=0)
    assert (directory / "sibling.png").read_bytes() == sibling
    assert not manifest.exists() and not frame.exists()

    test("frame-0001")
    shot = frame.read_bytes()
    invoke(command, app, demo, "--width", 16, code=0)
    assert frame.read_bytes() == shot
    refused = invoke(command, app, demo, "--format", "png", "--width", 16, code=1)
    assert "frame-0001.png" in refused.stderr and "already exists" in refused.stderr, refused.stderr
    assert frame.read_bytes() == shot and not manifest.exists()
    assert sorted(directory.glob("frame-*.png")) == [frame]


def main():
    app = Path(sys.argv[1]).resolve()
    command = sys.argv[2:]
    help_text = invoke(command, app, "--help", code=0).stdout
    assert "record SPEC [--format gif|png] [--width N]" in help_text
    with TemporaryDirectory(prefix="record-demo-cli-", dir=app) as tmp:
        fixture = Path(tmp)
        spec = fixture / f"{fixture.name}.scm"
        stored = app / ".macos/specs"
        directory = stored / spec.stem
        directory.mkdir(parents=True)
        try:
            preserves_outputs(command, app, spec, directory)
            interrupted_host(command, app, spec, directory)
            interrupted_host(command, app, spec, directory, terminal=True)
            same_stem(command, app, spec, directory)
        finally:
            shutil.rmtree(directory)
    assert not list((app / ".macos").glob("demo-run-*"))
    print("Demo validation, interrupted-host cleanup, same-stem screenshots, symbolic links and shared locking passed.")


if __name__ == "__main__":
    main()
