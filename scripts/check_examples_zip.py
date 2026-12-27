"""Check the pending examples ZIP against the shared nightly inventory rules."""

# Copyright © 2026 Luke Boswell
# SPDX-License-Identifier: UPL-1.0
# See LICENSE for the Universal Permissive License, Version 1.0.
# The limits, canonical() and inventory() come from
# roc-automation/actions/release-compatibility/archive.py at
# c554614bc0fe370558c10845ba94e9ef355fe11e.

from pathlib import Path
import re
import stat
import sys
import zipfile

MAX_ARCHIVE = 50_000_000
MAX_EXPANDED = 100_000_000
MAX_ENTRIES = 10_000
RESERVED = {"CON", "PRN", "AUX", "NUL", *(f"COM{i}" for i in range(1, 10)), *(f"LPT{i}" for i in range(1, 10))}


def canonical(name):
    if not name or name.startswith("/") or len(name) > 4096:
        raise ValueError("unsafe ZIP path")
    for part in name.split("/"):
        if (not re.fullmatch(r"[A-Za-z0-9_.-]{1,255}", part)
                or part in (".", "..") or part.endswith(".")
                or part.split(".", 1)[0].upper() in RESERVED):
            raise ValueError("unsafe ZIP path or reserved Windows filename")
    return name


def inventory(archive, root):
    canonical(root)
    if "/" in root:
        raise ValueError("invalid ZIP root")
    entries = archive.infolist()
    if not entries or len(entries) > MAX_ENTRIES:
        raise ValueError("examples ZIP entry limit exceeded")
    seen, spellings, files, directories = set(), {}, set(), set()
    expanded = 0
    for entry in entries:
        # orig_filename retains NUL bytes which ZipInfo.filename truncates.
        if entry.orig_filename != entry.filename:
            raise ValueError("ZIP member contains a NUL")
        name = canonical(entry.filename.removesuffix("/"))
        if name != root and not name.startswith(root + "/"):
            raise ValueError("ZIP member escapes the declared root")
        key = name.lower()
        if key in seen:
            raise ValueError("duplicate or case-colliding ZIP member")
        seen.add(key)
        # Include implicit parents: A/file and a/other collide on Windows too.
        parts = name.split("/")
        for length in range(1, len(parts) + 1):
            prefix = "/".join(parts[:length])
            previous = spellings.setdefault(prefix.lower(), prefix)
            if previous != prefix:
                raise ValueError("case-colliding ZIP directory")
        mode = entry.external_attr >> 16
        kind = stat.S_IFMT(mode)
        directory = entry.is_dir()
        if entry.create_system == 3:
            if kind != (stat.S_IFDIR if directory else stat.S_IFREG):
                raise ValueError("ZIP links and special files are forbidden")
        elif entry.create_system == 0:
            attributes = entry.external_attr & 0xFFFF
            if attributes & (0x08 | 0x40 | 0x400) or bool(attributes & 0x10) != directory:
                raise ValueError("unsupported DOS ZIP attributes")
        else:
            raise ValueError("unsupported ZIP metadata origin")
        if entry.flag_bits & 1 or entry.compress_type not in (zipfile.ZIP_STORED, zipfile.ZIP_DEFLATED):
            raise ValueError("encrypted or unsupported ZIP compression")
        if directory and entry.file_size:
            raise ValueError("ZIP directory has file content")
        expanded += entry.file_size
        if expanded > MAX_EXPANDED:
            raise ValueError("examples ZIP expansion limit exceeded")
        (directories if directory else files).add(key)
        directories.update("/".join(parts[:length]).lower() for length in range(1, len(parts)))
    if files & directories or not any(entry.filename == root + "/spec.json" for entry in entries):
        raise ValueError("ZIP lacks spec.json or has file/directory collisions")
    return entries


def main(source, root):
    try:
        if Path(source).stat().st_size > MAX_ARCHIVE:
            raise ValueError("examples ZIP download limit exceeded")
        with zipfile.ZipFile(source) as archive:
            inventory(archive, root)
    except (OSError, ValueError, zipfile.BadZipFile) as error:
        print(f"{root}.zip: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(*sys.argv[1:]))
