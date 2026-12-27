"""Exercise the real record command and inspect both files immediately on exit."""

from pathlib import Path
import re
import shutil
import struct
import subprocess
from tempfile import TemporaryDirectory


ROOT = Path(__file__).resolve().parents[2]
COUNTER = ROOT / "examples/counter"
DEMO = Path("tests/specs/demo.scm")
OUTPUT = Path(".macos/specs/demo")


def record(app, *args):
    command = ["roc", str(ROOT / "cli/main.roc"), "--", "record", str(DEMO), *args]
    run = subprocess.run(command, cwd=app, capture_output=True, text=True, timeout=240)
    assert run.returncode == 0, (run.returncode, run.stdout, run.stderr)
    match = re.search(r"^Recorded (.+) \((\d+) bytes, (\d+) frames, (\d+) ms\)\.$", run.stdout, re.M)
    assert match, run.stdout
    size, count, duration = map(int, match.groups()[1:])
    assert 2 <= count <= 1200, count
    return Path(match[1]), size, count, duration


def gif_frames(data):
    """Count actual image descriptors and their delays, skipping compressed data."""
    assert data[:6] == b"GIF89a", data[:6]
    width, height, flags = struct.unpack_from("<HHB", data, 6)
    assert width == 800 and height > 0, (width, height)

    def palette_bytes(packed):
        return 3 * (2 << (packed & 7)) if packed & 0x80 else 0

    offset = 13 + palette_bytes(flags)
    delays = []
    pending = None
    while offset < len(data):
        marker = data[offset]
        offset += 1
        if marker == 0x3B:
            assert offset == len(data) and pending is None, "Unexpected data after GIF trailer"
            return delays
        if marker == 0x21:
            label = data[offset]
            offset += 1
            if label == 0xF9:
                assert pending is None and data[offset] == 4
                pending = struct.unpack_from("<H", data, offset + 2)[0] * 10
                assert pending >= 10, "Missing GIF frame delay"
        else:
            assert marker == 0x2C and pending is not None, (offset, marker)
            delays.append(pending)
            pending = None
            offset += 9 + palette_bytes(data[offset + 8]) + 1  # Descriptor, palette, LZW code size.
        while data[offset] != 0:
            offset += 1 + data[offset]
        offset += 1
    raise AssertionError("GIF had no trailer when the command returned")


def main():
    # Keep the app as deep as examples/counter so its local platform still
    # resolves. A contributor's own spec outputs remain outside this copy.
    with TemporaryDirectory(prefix="counter-record-", dir=ROOT / "build") as directory:
        app = Path(directory)
        for name in ("src", "logic", "config", "assets", "tests"):
            if (COUNTER / name).is_dir():
                shutil.copytree(COUNTER / name, app / name)
        waits = sum(map(int, re.findall(r"\(wait\s+(\d+)\)", (app / DEMO).read_text(encoding="utf-8"))))
        assert waits > 0
        path, size, count, duration = record(app, "--format", "png", "--width", "320")
        assert path == OUTPUT, path
        manifest = app / OUTPUT / "frames.txt"
        frames = manifest.read_text(encoding="utf-8").splitlines()
        assert len(frames) == count, frames
        total = 0
        actual_size = manifest.stat().st_size
        previous = None
        for i, line in enumerate(frames, start=1):
            filename, ms = line.split("\t")
            assert filename == f"frame-{i:04d}.png" and int(ms) > 0, line
            data = (app / OUTPUT / filename).read_bytes()
            assert data.startswith(b"\x89PNG\r\n\x1a\n") and data.endswith(b"IEND\xaeB\x60\x82")
            width, height = struct.unpack_from(">II", data, 16)
            assert width == 320 and height > 0
            assert previous != data, "Repeated frame was stored twice"
            previous = data
            total += int(ms)
            actual_size += len(data)
        assert actual_size == size and total == duration, (actual_size, size, total, duration)
        assert abs(duration - waits) <= waits * 0.2, (duration, waits)
        path, size, count, duration = record(app)
        assert path == OUTPUT / "demo.gif", path
        gif = (app / path).read_bytes()
        delays = gif_frames(gif)
        assert len(gif) == size and len(delays) == count, (len(gif), size, delays, count)
        assert sum(delays) == duration, (delays, duration)
        assert not manifest.exists() and not list((app / OUTPUT).glob("frame-*.png"))
        print(f"Counter recorded {len(frames)} PNG frames in {total} ms and {count} complete GIF frames in {duration} ms.")


if __name__ == "__main__":
    main()
