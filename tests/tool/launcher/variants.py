"""Exercise the checkout tool with controlled compiler calls."""
import os
from pathlib import Path
from platform import machine
import subprocess
import sys
from tempfile import TemporaryDirectory
from time import monotonic, sleep
from zipfile import ZipFile


def main():
    repo = Path.cwd()
    (repo / "build").mkdir(exist_ok=True)
    with TemporaryDirectory(prefix="variant-test-", dir=repo / "build") as tmp:
        work = Path(tmp)
        if len(sys.argv) > 1:
            launcher = Path(sys.argv[1]).resolve()
        else:
            launcher = work / "macos"
            subprocess.run(
                ["roc", "build", "--opt=dev", "cli/main.roc", f"--output={launcher}"],
                check=True,
            )
        run_cases(work, launcher)


def wait_for(project, marker, process):
    deadline = monotonic() + 15
    while not (project / marker).exists():
        if process.poll() is not None or monotonic() >= deadline:
            raise AssertionError(f"process did not reach {marker}: {process.poll()}")
        sleep(0.01)


def run_cases(work, launcher):
    project = work / "app"
    (project / "src").mkdir(parents=True)
    (project / "src/main.roc").write_text("# The controlled compiler records its arguments.\n")
    (project / "tests/specs").mkdir(parents=True)
    (project / "tests/specs/dummy.scm").write_text(
        '(test "dummy" (steps (expect-visible (text "x"))))\n'
    )
    bin_dir = work / "bin"
    bin_dir.mkdir()
    compiler = bin_dir / "roc"
    compiler.write_text(
        """#!/usr/bin/env python3
from pathlib import Path
import os
import struct
import subprocess
import sys
import time

Path("compiler-ran").touch()
args = sys.argv[1:]
if "--target=x64mac" in args:
    Path("second-slice").touch()
    deadline = time.monotonic() + 15
    while not Path("resume").exists():
        if time.monotonic() >= deadline:
            raise SystemExit("timed out waiting for the second selection")
        time.sleep(0.01)
    if os.getenv("VARIANT_FAIL_COMPILE"):
        raise SystemExit(17)
if "build" in args:
    target = 7 if "--target=x64mac" in args else 12
    subtype = 3 if target == 7 else 0
    output = next(arg.removeprefix("--output=") for arg in args if arg.startswith("--output="))
    if os.getenv("VARIANT_TEST_RUN"):
        subprocess.run(["cc", "-x", "c", "-", "-o", output], check=True, text=True, input='''
#include <stdio.h>
int main(int count, char **args) { return printf("Running selected program: %s", args[0]) < 0; }
''')
    else:
        selected = Path("config/selected/build.txt").read_bytes()
        Path(output).write_bytes(struct.pack(
            "<14I24x", 0xFEEDFACF, (1 << 24) + target, subtype, 2, 1, 24, 0, 0,
            0x32, 24, 1, 11 << 16, 11 << 16, 0,
        ) + selected)
"""
    )
    compiler.chmod(0o755)
    signer = bin_dir / "codesign"
    signer.write_text(
        """#!/usr/bin/env python3
from pathlib import Path
import os
import sys
import time

session = os.getenv("VARIANT_SIGN_SESSION")
if session and "--force" in sys.argv:
    Path(f"signer-{session}").touch()
    deadline = time.monotonic() + 15
    while not Path(f"resume-{session}").exists():
        if time.monotonic() >= deadline:
            raise SystemExit("timed out waiting to resume the signer")
        time.sleep(0.01)
"""
    )
    signer.chmod(0o755)
    env = {key: value for key, value in os.environ.items() if not key.startswith("MACOS_")}
    env.update({"PATH": f"{bin_dir}{os.pathsep}{os.environ['PATH']}", "MACOS_SIGN_TOOL": "codesign"})

    def run(*args):
        return subprocess.run(
            [launcher, *args], cwd=project, env=env, capture_output=True, text=True,
            timeout=20,
        )

    def fails(result, message):
        assert result.returncode != 0, result
        assert result.stderr.splitlines()[-1] == message, result
        assert len(result.stderr.splitlines()) == (2 if "during compilation" in message else 1), result

    fails(
        run("build", "--config", "release"),
        'Config variant "release" is unavailable (there are no variants under config/).',
    )
    assert not (project / "compiler-ran").exists()
    unconfigured = run("test", "--check", "--skip-expects")
    assert unconfigured.returncode == 0 and unconfigured.stderr == "", unconfigured
    (project / "compiler-ran").unlink()
    release = project / "config/release"
    dev = project / "config/dev"
    release.mkdir(parents=True)
    dev.mkdir()
    dev.with_name("dev-local").mkdir()
    (release / "build.txt").write_text("release")
    (release / "release-only.txt").write_text("old")
    (dev / "build.txt").write_text("dev")
    (dev / "local.example.txt").write_text("sample")
    (dev / ".DS_Store").write_text("ignored")
    selected = project / "config/selected"
    expect_names = '"dev", "dev-local", "release"'
    for name in ("", "../x", "selected", "a/b", "a\\b"):
        escaped = name.replace("\\", "\\\\")
        fails(
            run("build", "--config", name),
            f'Invalid config variant "{escaped}" (available variants are {expect_names}).',
        )
    fails(
        run("build", "--config", "staging"),
        f'Config variant "staging" is unavailable (available variants are {expect_names}).',
    )
    for command in (("package",), ("ci", "package")):
        for name in ("dev", "dev-local"):
            fails(
                run(*command, "--config", name),
                f'Packaging refuses the development config variant "{name}", so choose a shipping variant.',
            )
    fails(
        run("test", "--config", "dev", "--check", "--skip-expects"),
        'Copy the matching example files to "config/dev/local.txt" before using this config variant.',
    )
    assert not selected.exists()
    assert not (project / "compiler-ran").exists()
    (dev / "local.txt").write_text("filled")
    outside = project / "outside.txt"
    outside.write_text("outside")
    link = dev / "outside-link.txt"
    link.symlink_to(outside)
    unsafe = run("test", "--config", "dev", "--check", "--skip-expects")
    assert unsafe.returncode != 0 and "is unsafe or does not resolve" in unsafe.stderr, unsafe
    assert not selected.exists()
    assert not (project / "compiler-ran").exists()
    link.unlink()
    (dev / "local-link.txt").symlink_to("local.txt")

    (project / "macos.json").mkdir()
    invalid = run("build", "--id", "invalid")
    assert invalid.returncode == 2 and '--id, "invalid", is not a bundle identifier' in invalid.stderr, invalid
    assert not (project / ".macos").exists()
    (project / "macos.json").rmdir()

    for compile_fails in (False, True):
        if compile_fails:
            env["VARIANT_FAIL_COMPILE"] = "1"
            (project / "second-slice").unlink()
            (project / "resume").unlink()
        with subprocess.Popen(
            [launcher, "build", "--profile", "dev"], cwd=project, env=env,
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
        ) as initial:
            try:
                wait_for(project, "second-slice", initial)
                stamp = (selected / ".macos-variant").read_text()
                assert stamp.startswith("release\t"), stamp
                lock = project / "config/.selected.lock"
                lock.mkdir()
                try:
                    fails(
                        run("test", "--config", "dev", "--check", "--skip-expects"),
                        "Another config selection holds config/.selected.lock, so retry after it finishes.",
                    )
                    assert (selected / ".macos-variant").read_text() == stamp
                    assert not list(lock.parent.glob(".selected.tmp-*"))
                finally:
                    lock.rmdir()
                replacement = run("test", "--config", "dev", "--check", "--skip-expects")
                assert replacement.returncode == 0, replacement
                assert replacement.stderr == "Using config dev\n", replacement
                assert (selected / ".macos-variant").read_text().startswith("dev\t")
                assert sorted(path.name for path in selected.iterdir()) == [
                    ".macos-variant", "build.txt", "local-link.txt", "local.txt",
                ]
                assert (selected / "local-link.txt").read_text() == "filled"
                assert not (selected / "local-link.txt").is_symlink()
            finally:
                (project / "resume").touch()
                stdout, stderr = initial.communicate(timeout=20)
            fails(
                subprocess.CompletedProcess(initial.args, initial.returncode, stdout, stderr),
                'Another selection replaced config "release" during compilation, so rerun the command.',
            )
            assert not (project / "app.app").exists()
            assert not list((project / ".macos").glob("build-*"))
    del env["VARIANT_FAIL_COMPILE"]

    env["VARIANT_TEST_RUN"] = "1"
    native_target = "arm64mac" if machine() == "arm64" else "x64mac"
    launched = run("run", "--target", native_target, "--config", "dev")
    del env["VARIANT_TEST_RUN"]
    assert launched.returncode == 0, launched
    assert launched.stderr == "Using config dev\n", launched
    assert "Running selected program: .macos/build-" in launched.stdout, launched

    dist = project / "dist"
    downloads = work / "downloads"
    downloads.mkdir()
    dist.symlink_to(downloads, target_is_directory=True)
    public_program = project / "app.app/Contents/MacOS/app"

    def package_while_paused(session, variant, action):
        with subprocess.Popen(
            [launcher, "package", "--config", variant, "--target", "arm64mac"],
            cwd=project, env={**env, "VARIANT_SIGN_SESSION": session},
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
        ) as packaging:
            try:
                wait_for(project, f"signer-{session}", packaging)
                action()
            finally:
                (project / f"resume-{session}").touch()
                stdout, stderr = packaging.communicate(timeout=20)
        return subprocess.CompletedProcess(packaging.args, packaging.returncode, stdout, stderr)

    def check_publication(expected):
        archives = list(dist.glob("*.zip"))
        assert len(archives) == 1, archives
        with ZipFile(archives[0]) as archive:
            assert all(path.startswith("app.app/") for path in archive.namelist())
            member = "app.app/Contents/MacOS/app"
            assert archive.read(member) == public_program.read_bytes()
            assert archive.read(member).endswith(expected)
            assert archive.getinfo(member).external_attr >> 16 & 0o111
        return archives[0]

    def replace_with_dev():
        replacement = run("build", "--target", "arm64mac", "--config", "dev")
        assert replacement.returncode == 0, replacement
        assert public_program.read_bytes().endswith(b"dev")

    release_package = package_while_paused("dev-build", "release", replace_with_dev)
    assert release_package.returncode == 0, release_package
    archive = check_publication(b"release")

    staging = project / "config/staging"
    staging.mkdir()
    (staging / "build.txt").write_text("staging")

    def package_staging():
        replacement = run("package", "--config", "staging", "--target", "arm64mac")
        assert replacement.returncode == 0, replacement
        check_publication(b"staging")

    release_package = package_while_paused("other-package", "release", package_staging)
    assert release_package.returncode == 0, release_package
    assert check_publication(b"release") == archive

    before_zip = archive.read_bytes()
    before_program = public_program.read_bytes()
    before_app_inode = (project / "app.app").stat().st_ino

    def block_archive_backup():
        # The signer runs after the private archive directory is reserved.
        # Occupy the backup destination so the second replacement fails.
        stages = list(downloads.glob(".package-*"))
        assert len(stages) == 1 and stages[0].is_dir(), stages
        (stages[0] / "previous.zip").mkdir()

    rolled_back = package_while_paused("rollback", "staging", block_archive_backup)
    assert rolled_back.returncode != 0, rolled_back
    assert 'PathErr(' in rolled_back.stderr and 'dist/app-0.1-arm64mac.zip' in rolled_back.stderr, rolled_back
    assert archive.read_bytes() == before_zip
    assert public_program.read_bytes() == before_program
    assert (project / "app.app").stat().st_ino == before_app_inode
    assert check_publication(b"release") == archive
    assert not (project / ".macos/.bundle.lock").exists()
    assert not list(downloads.glob(".package-*"))
    assert not list((project / ".macos").glob("build-*"))

    dev_start = run("dev")
    assert dev_start.returncode == 0, dev_start
    assert dev_start.stderr == "Using config dev\nRestart dev after changing config files.\n", dev_start
    dev.rename(project / "disabled-dev")
    release_start = run("dev")
    assert release_start.returncode == 0, release_start
    assert release_start.stderr == "Using config release\nRestart dev after changing config files.\n", release_start
    dev = project / "disabled-dev"
    dev.rename(project / "config/dev")
    (selected / ".macos-variant").unlink()
    fails(
        run("build", "--config", "release"),
        "Move config/selected aside before building because it has no valid tool stamp.",
    )
    assert (selected / "build.txt").read_text() == "release"
    assert not list((project / "config").glob(".selected.*"))
    print("Build variant selection, universal-build stamp conflicts, overlapping packages and publication rollback passed.")


if __name__ == "__main__":
    main()
