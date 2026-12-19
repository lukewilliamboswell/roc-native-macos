"""Copy a candidate and change one byte of one recorded expectation."""
import json
import shutil
import sys
from pathlib import Path
from zipfile import ZipFile

source, scratch = map(Path, sys.argv[1:])
(archive,) = source.glob("roc-native-macos-examples-*.zip")
for bundle in source.glob("*.tar.zst"):
    shutil.copyfile(bundle, scratch / bundle.name)

suite_path = f"{archive.stem}/spec.json"
with ZipFile(archive) as original, ZipFile(scratch / archive.name, "w") as mutated:
    for entry in original.infolist():
        contents = original.read(entry)
        if entry.filename == suite_path:
            suite = json.loads(contents)
            example = suite["apps"][0]
            case = example["cases"][0]
            # Every completed spec prints a protocol marker on stdout, so
            # changing its first @ to ! is exactly one ASCII byte.
            before = case["stdout"].encode("utf-8")
            offset = before.index(b"@")
            case["stdout"] = (before[:offset] + b"!" + before[offset + 1:]).decode("utf-8")
            contents = json.dumps(suite, ensure_ascii=False).encode("utf-8")
            print(f"{example['path']} [{case['name']}]")
        mutated.writestr(entry, contents)
