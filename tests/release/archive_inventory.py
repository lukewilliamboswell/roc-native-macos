"""Exercise the inventory check on the ZIP that record would publish."""

import stat
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from zipfile import ZIP_DEFLATED, ZIP_STORED, ZipFile, ZipInfo

CHECK = Path(__file__).resolve().parents[2] / "scripts/check_examples_zip.py"
ROOT = "roc-native-macos-examples-0.0.1-dryrun"


def member(name, compression=ZIP_DEFLATED):
    entry = ZipInfo(f"{ROOT}/{name}")
    entry.create_system = 3
    entry.external_attr = (stat.S_IFREG | 0o644) << 16
    entry.compress_type = compression
    return entry


def write_zeros(archive, name, size, compression=ZIP_DEFLATED):
    chunk = bytes(1_000_000)
    with archive.open(member(name, compression), "w") as stream:
        blocks, tail = divmod(size, len(chunk))
        for _ in range(blocks):
            stream.write(chunk)
        stream.write(chunk[:tail])


class ArchiveInventory(unittest.TestCase):
    def setUp(self):
        workspace = tempfile.TemporaryDirectory()
        self.addCleanup(workspace.cleanup)
        self.pending = Path(workspace.name) / f".{ROOT}.pending.zip"

    def verify(self, error=None):
        result = subprocess.run(
            [sys.executable, "-I", str(CHECK), str(self.pending), ROOT],
            capture_output=True, text=True, check=False,
        )
        if error is None:
            self.assertEqual(result.returncode, 0, result.stderr)
        else:
            self.assertEqual(result.returncode, 1, result.stderr)
            self.assertIn(error, result.stderr)

    def write_members(self, *names):
        with ZipFile(self.pending, "w") as archive:
            archive.writestr(member("spec.json"), "{}")
            for name in names:
                archive.writestr(member(name), "example")

    def test_valid_file_only_archive(self):
        self.write_members("README.md", "examples/counter/src/main.roc")
        self.verify()

    def test_compressed_limit(self):
        with ZipFile(self.pending, "w") as archive:
            archive.writestr(member("spec.json"), "{}")
            write_zeros(archive, "examples/media.bin", 50_000_000, ZIP_STORED)
        self.verify("download limit exceeded")

    def test_expanded_limit(self):
        with ZipFile(self.pending, "w") as archive:
            archive.writestr(member("spec.json"), "{}")
            write_zeros(archive, "examples/first.bin", 50_000_000)
            write_zeros(archive, "examples/second.bin", 50_000_000)
        self.assertLess(self.pending.stat().st_size, 50_000_000)
        self.verify("expansion limit exceeded")

    def test_case_colliding_files(self):
        self.write_members("examples/Counter.roc", "examples/counter.roc")
        self.verify("case-colliding ZIP member")

    def test_case_colliding_implicit_parent_directories(self):
        self.write_members("examples/Counter/one.roc", "examples/counter/two.roc")
        self.verify("case-colliding ZIP directory")


if __name__ == "__main__":
    unittest.main()
