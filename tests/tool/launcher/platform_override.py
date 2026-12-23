"""Exercise local platform replacement and init with the real Roc compiler."""
from pathlib import Path
from tempfile import TemporaryDirectory
import os
import platform
import plistlib
import re
import shutil
import subprocess
import sys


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
        if len(sys.argv) > 1:
            launcher = Path(sys.argv[1]).resolve()
        else:
            launcher = root / "macos"
            subprocess.run(
                ["roc", "build", "--opt=dev", "cli/main.roc", f"--output={launcher}"],
                check=True,
            )
        check_paths(repo, root, launcher)
        check_simple_init(repo, root, launcher)
        check_invalid_metadata(root, launcher)
        check_document_type(repo, root, launcher)


def check_invalid_metadata(root, launcher):
    app = root / "invalid-metadata"
    app.mkdir()
    path = app / "macos.json"
    for data, message in (
        (b'{"name":"\xff"}', "macos.json"),
        (b'{\r"url_schemes":[\r"http"\r]\r}', "line 3"),
        (b'{\r\n"document_types":[{\r"name":"bad\\uFFFF","types":["public.data"]}]}', "line 3"),
    ):
        path.write_bytes(data)
        failure = invoke(launcher, app, "build", code=1)
        assert len(failure.stderr.splitlines()) == 1 and message in failure.stderr, failure.stderr
        assert "Building " not in failure.stdout, failure.stdout


def link_engine(repo, root):
    # Roc reads a relative package path from the link's own folder. Put the
    # engine's checkout at the same place beside this one.
    named = re.search(r'engine: "([^"]+)"', (repo / "platform/main.roc").read_text())[1]
    if not named.startswith("https://"):
        checkout = Path(named).parent.parent
        link = Path(os.path.normpath(root / "platform" / checkout))
        link.symlink_to((repo / "platform" / checkout).resolve(), target_is_directory=True)


def check_document_type(repo, root, launcher):
    # Bring this Mac's host up to date with the incremental build. It keeps a
    # host that the full gate compiled from clean.
    target = "x64mac" if platform.machine() == "x86_64" else "arm64mac"
    if sys.platform == "darwin":
        subprocess.run(
            ["roc-stable", "scripts/build.roc", "--", "--platform", "--native"],
            env=os.environ | {"ROC": "roc"}, check=True,
        )
    else:
        targets = repo / "platform/targets"
        if not (targets / target / "libhost.a").is_file() or not (targets / "macos-sysroot").is_dir():
            print("Checksum bundle needs the built Mac platform. Skipping on this system.")
            return

    source = repo / "examples/checksum"
    root = root / "checkout"
    root.mkdir()
    (root / "platform").symlink_to(repo / "platform", target_is_directory=True)
    link_engine(repo, root)
    app = root / "examples/checksum"
    for directory in ("src", "logic", "assets"):
        shutil.copytree(source / directory, app / directory)
    shutil.copyfile(source / "macos.json", app / "macos.json")
    subprocess.run(
        [launcher, "build", "--target", target, "--profile", "dev"],
        cwd=app, check=True,
    )
    with (app / "Checksum.app/Contents/Info.plist").open("rb") as stream:
        plist = plistlib.load(stream)
    assert plist["CFBundleDocumentTypes"] == [{
        "CFBundleTypeName": "Data",
        "CFBundleTypeRole": "Viewer",
        "LSItemContentTypes": ["public.data"],
        "LSHandlerRank": "Alternate",
    }], plist
    assert "CFBundleURLTypes" not in plist, plist
    print("Checksum declares public.data as an alternate viewer.")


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


def check_simple_init(repo, root, launcher):
    replacement = repo / "platform/main.roc"
    for args, directory in [
        (("--simple", "--platform", replacement, "simple-first"), "simple-first"),
        (("simple-last", "--platform", replacement, "--simple"), "simple-last"),
    ]:
        result = invoke(launcher, root, "init", *args)
        assert "a counter to build on" in result.stdout
        assert "roc run macos init DIR" in result.stdout
        app = root / directory
        assert (app / "tests/specs/increment.scm").is_file()
        assert not (app / "logic").exists()
        assert not (app / "macos.roc").exists()
        invoke(launcher, app, "test", "--check", "--skip-expects")

    here = root / "simple-here"
    here.mkdir()
    invoke(launcher, here, "init", "--simple", "--platform", replacement)
    assert "com.example.simple-here" in (here / "macos.json").read_text()
    assert "Usage: roc run macos init [--simple] [DIR] [--platform PLATFORM]" in invoke(
        launcher, root, "init", "--help"
    ).stdout

    for args in [
        ("--simple", "--simple", "invalid"),
        ("--simple", "--bare", "invalid"),
        ("--simple", "invalid", "extra"),
    ]:
        result = invoke(launcher, root, "init", *args, code=2)
        assert result.stderr.count("\n") == 1
        assert "roc run macos init [--simple] [DIR] [--platform PLATFORM]" in result.stderr
        assert not (root / "invalid").exists()
        assert not (root / "extra").exists()
    print("Counter init, platform overrides, help and invalid options passed.")


if __name__ == "__main__":
    main()
