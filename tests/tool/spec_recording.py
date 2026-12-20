"""Exercise spec recording through the installed tool on the bundle's starter."""

from contextlib import closing
from pathlib import Path
from tempfile import TemporaryDirectory
import sqlite3
import subprocess
import sys
import time


def invoke(command, app, *args, code=0):
    result = subprocess.run(
        [*command, "test", "--skip-expects", *args], cwd=app,
        capture_output=True, text=True, timeout=45,
    )
    assert result.returncode == code, (args, result.stdout, result.stderr)
    return result


def spec(step="(wait 1)"):
    return f'(test "recording" (steps {step}))\n'


def metadata(capture):
    with closing(sqlite3.connect(f"{capture.as_uri()}?mode=ro", uri=True)) as db:
        return dict(db.execute("SELECT key, value FROM metadata"))


def check_hidden_and_invalid(command, app, fixtures, stored):
    hidden = fixtures / ".hidden.scm"
    hidden.write_text(spec())
    capture = stored / ".hidden" / "observatory.db"
    args = "--specs", str(fixtures), "--observe=lossless"
    recorded = invoke(command, app, *args)
    assert f"PASS {hidden}\n  Observatory: {capture}\n" in recorded.stdout, recorded.stdout
    assert metadata(capture)["final_state"] == "complete"
    previous = capture.read_bytes()
    fileless = invoke(command, app, "--specs", str(fixtures), "--observe=signposts,to=none")
    assert f"PASS {hidden}" in fileless.stdout and "Observatory:" not in fileless.stdout, fileless.stdout
    assert capture.read_bytes() == previous
    assert not (capture.parent / ".observe.lock").exists() and not (app / "none").exists()
    hidden.write_text("(test malformed")
    failed = invoke(command, app, *args, code=1)
    assert f"FAIL {hidden}" in failed.stdout and "Observatory:" not in failed.stdout, failed.stdout
    assert capture.read_bytes() == previous
    hidden.unlink()

    # The capture path itself can span lines in the host's completion message.
    split = fixtures / "split\nname.scm"
    split.write_text(spec())
    multiline = stored / split.stem / "observatory.db"
    result = invoke(command, app, *args)
    assert f"PASS {split}\n  Observatory: {multiline}\n" in result.stdout, result.stdout
    assert metadata(multiline)["final_state"] == "complete"
    split.unlink()

    for name in ("", ".", ".."):
        unsafe = fixtures / f"{name}.scm"
        unsafe.write_text(spec())
        failed = invoke(command, app, *args, code=2)
        assert f'Rename "{unsafe.name}"' in failed.stderr, failed.stderr
        assert capture.read_bytes() == previous
        unsafe.unlink()


def check_symlinks_and_unlock(command, app, fixtures, stored):
    (fixtures / "links.scm").write_text(spec())
    args = "--specs", str(fixtures), "--metrics", "--observe", "links"
    directory = stored / "links"
    sidecar = directory / "observatory.db-wal"
    outside = fixtures / "private"
    outside.mkdir()
    old = outside / "observatory.db"
    old.write_bytes(b"keep this file")
    for path in (stored.parent, stored, directory):
        saved = path.with_name(f"{path.name}-recording-test")
        existed = path.exists()
        if existed:
            path.rename(saved)
        path.symlink_to(outside, target_is_directory=True)
        try:
            failed = invoke(command, app, *args, code=1)
            assert "free of symbolic links" in failed.stderr, failed.stderr
            assert old.read_bytes() == b"keep this file"
            assert sorted(outside.iterdir()) == [old]
        finally:
            path.unlink()
            if existed:
                saved.rename(path)

    directory.mkdir()
    sidecar.mkdir()
    failed = invoke(command, app, *args, code=1)
    assert "because it is not a regular file" in failed.stderr, failed.stderr
    assert not (directory / ".observe.lock").exists()
    sidecar.rmdir()

    sidecar.symlink_to(outside / "missing")
    failed = invoke(command, app, *args, code=1)
    assert "because it is not a regular file" in failed.stderr, failed.stderr
    assert sidecar.is_symlink() and not (directory / ".observe.lock").exists()
    sidecar.unlink()
    invoke(command, app, *args)
    assert metadata(directory / "observatory.db")["final_state"] == "complete"


def check_process_failure(command, app, fixtures, stored):
    failing = fixtures / "failure.scm"
    failing.write_text(spec('(phase "missing benchmark")'))
    args = "--specs", str(fixtures), "--metrics", "--observe=lossless", "failure"
    directory = stored / "failure"
    failed = invoke(command, app, *args, code=1)
    assert f"FAIL {failing}" in failed.stdout, failed.stdout
    assert "Measurements failed for 1 of 1 specs" in failed.stderr, failed.stderr
    assert not (directory / ".observe.lock").exists()
    failing.write_text(spec())
    invoke(command, app, *args)
    assert metadata(directory / "observatory.db")["final_state"] == "complete"


def check_missing_capture(command, fixture):
    # A successful process that has no recorder must also fail recorded metrics.
    app = fixture / "no-recorder"
    (app / "src").mkdir(parents=True)
    (app / "tests/specs").mkdir(parents=True)
    (app / "src/main.roc").write_text(
        'app [main!] { cli: platform "https://github.com/roc-lang/basic-cli/releases/download/0.28.1/'
        '7brgwR8YUqfeGrkdfF1V4GPPN7DnP7ftqub9KcrTEZtr.tar.zst" }\n'
        'import cli.Path\n'
        'main! = |_args| {\n'
        '    path = Path.utf8(".macos/specs/no-capture/failure.png")\n'
        '    Path.write_utf8!(path, "held until the final verdict") ? |_| Exit(1)\n'
        '    Ok({})\n'
        '}\n'
    )
    (app / "tests/specs/no-capture.scm").write_text(spec())
    result = invoke(command, app, "--metrics", "--observe", "--screenshot-on-failure", code=1)
    image = ".macos/specs/no-capture/failure.png"
    assert f"Screenshot: {image}" in result.stdout, result.stdout
    assert (app / image).read_text() == "held until the final verdict"
    assert "the observatory did not complete the recording" in result.stdout, result.stdout
    assert "Observatory:" not in result.stdout, result.stdout
    assert "Measurements failed for 1 of 1 specs" in result.stderr, result.stderr
    assert not (app / ".macos/specs/no-capture/.observe.lock").exists()


def check_overlap(command, app, fixtures, stored):
    source = fixtures / "overlap.scm"
    source.write_text(spec('(screenshot "before-wait") (wait 16000)'))
    alternate = fixtures / "other"
    alternate.mkdir()
    (alternate / source.name).write_text(spec())
    directory = stored / "overlap"
    capture = directory / "observatory.db"
    sidecars = [directory / f"observatory.db-{suffix}" for suffix in ("shm", "wal")]
    args = "--specs", str(fixtures), "--observe=lossless", "overlap"
    with subprocess.Popen(
        [*command, "test", "--skip-expects", "--metrics", *args], cwd=app,
        stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
    ) as first:
        try:
            deadline = time.monotonic() + 25
            live_files = [capture, *sidecars, directory / "before-wait.png"]
            while not all(path.is_file() for path in live_files) and first.poll() is None and time.monotonic() < deadline:
                time.sleep(0.02)
            assert all(path.is_file() for path in live_files) and first.poll() is None, "No active capture to overlap."
            inodes = {path: path.stat().st_ino for path in live_files}
            denied = invoke(command, app, *args, code=1)
            assert "Another spec run holds" in denied.stderr, denied.stderr
            assert first.poll() is None and all(path.stat().st_ino == value for path, value in inodes.items())
            plain = invoke(command, app, "--specs", str(alternate), "overlap", code=1)
            assert "Another spec run holds" in plain.stderr, plain.stderr
            assert first.poll() is None and all(path.stat().st_ino == value for path, value in inodes.items())
            out, err = first.communicate(timeout=25)
            assert first.returncode == 0, (out, err)
            assert f"MEASURE {source}" in out and f"Observatory: {capture}" in out, out
        finally:
            if first.poll() is None:
                first.kill()
                first.communicate()
    assert not (directory / ".observe.lock").exists()
    assert metadata(capture)["final_state"] == "complete"
    assert (directory / "before-wait.png").read_bytes().startswith(b"\x89PNG")
    source.write_text(spec())
    invoke(command, app, *args)
    assert not (directory / "before-wait.png").exists()
    assert metadata(capture)["final_state"] == "complete"


def main():
    app = Path(sys.argv[1]).resolve()
    command = sys.argv[2:]
    stored = app / ".macos/specs"
    with TemporaryDirectory(prefix="recording-specs-", dir=app) as tmp:
        fixtures = Path(tmp)
        check_hidden_and_invalid(command, app, fixtures, stored)
        check_symlinks_and_unlock(command, app, fixtures, stored)
        check_process_failure(command, app, fixtures, stored)
        check_missing_capture(command, fixtures)
        check_overlap(command, app, fixtures, stored)
    assert not list((app / ".macos").glob("spec-run-*"))
    print("Spec recording paths, parse failures, metrics failures and overlapping runs passed.")


if __name__ == "__main__":
    main()
