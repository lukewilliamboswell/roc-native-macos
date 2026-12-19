"""Exercise local platform replacement and init with the real Roc compiler."""
from pathlib import Path
from tempfile import TemporaryDirectory
import subprocess


def invoke(launcher, cwd, *args, code=0):
    result = subprocess.run(
        [launcher, *args], cwd=cwd, capture_output=True, text=True, timeout=30
    )
    assert result.returncode == code, (args, result.stdout, result.stderr)
    return result


def main():
    repo = Path.cwd()
    build = repo / "build"
    build.mkdir(exist_ok=True)
    with TemporaryDirectory(prefix="platform-override-", dir=build) as tmp:
        root = Path(tmp)
        launcher = root / "macos"
        subprocess.run(
            ["roc", "build", "--opt=dev", "cli/main.roc", f"--output={launcher}"],
            check=True,
        )
        check_paths(repo, root, launcher)


def check_paths(repo, root, launcher):
    app = root / "counter"
    entry = app / "src/main.roc"
    entry.parent.mkdir(parents=True)
    specs = app / "tests/specs"
    specs.mkdir(parents=True)
    (specs / "increment.scm").write_bytes(
        (repo / "examples/counter/tests/specs/increment.scm").read_bytes()
    )
    body = (repo / "examples/counter/src/main.roc").read_text().partition("\n")[2]
    original = root / "original/main.roc"
    original.parent.mkdir()
    original.write_text("This is a deliberately broken platform.")
    entry.write_text(
        'app [main, grants, Color.*] { pf: platform "../../absent/../original/main.roc" }\n'
        + body
        + "\nColor := [Red, Blue]\n"
    )
    before = entry.read_bytes()

    # The directory before '..' is a symlink. Resolving it lexically would
    # send this replacement to root/platform instead of physical/platform.
    physical = root / "physical"
    (physical / "child").mkdir(parents=True)
    (physical / "platform").symlink_to(repo / "platform", target_is_directory=True)
    (root / "alias").symlink_to(physical / "child", target_is_directory=True)
    replacement = "alias/../platform/main.roc"
    invoke(launcher, app, "test", "--check", "--skip-expects", "--platform", f"../{replacement}")
    assert entry.read_bytes() == before

    for directory in ["//" + str(root / "double-slash").lstrip("/"), "alias/../new-app"]:
        invoke(launcher, root, "init", directory, "--platform", replacement)
        invoke(launcher, root / directory, "test", "--check", "--skip-expects")
        assert not (root / directory / "macos.roc").exists()
    here = root / "in-place"
    here.mkdir()
    invoke(launcher, here, "init", ".", "--platform", f"../{replacement}")
    invoke(launcher, here, "test", "--check", "--skip-expects")
    assert not (here / "macos.roc").exists()
    assert (physical / "new-app/src/main.roc").is_file()

    bidi_controls = (0x061C, 0x200E, 0x200F, *range(0x202A, 0x202F), *range(0x2066, 0x206A))
    for control in ["\v", "\f", "\x7f", "\x85", *(chr(value) for value in bidi_controls)]:
        result = invoke(
            launcher, root, "init", "invalid", "--platform", f"bad{control}/main.roc", code=1
        )
        assert "unsupported control characters" in result.stderr
        assert not (root / "invalid").exists()
    print("Local platform paths, constructor exposures, and invalid init literals passed.")


if __name__ == "__main__":
    main()
