"""Stage print typography for roc-docs without changing the web manual."""

from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile


def print_span(match):
    # These names are recognisable in running text. Keep monospace for
    # ordinary words used literally, commands, expressions and other syntax.
    name = match[1]
    if (re.fullmatch(r"[A-Za-z][A-Za-z0-9]*(?:[._/-][A-Za-z0-9]+)*/?", name)
            and re.search(r"[._/]|[a-z][A-Z]|[A-Z][A-Z][a-z]", name)):
        return name
    return match[0]


def print_styles(text):
    # roc-docs 0.14.0 counts each styled run and its surrounding text
    # against a single 16,384 occurrence budget across the whole PDF.
    # Use the renderer's backend conditionals only around plain prose.
    result = []
    fence = None
    for block in text.split("\n\n"):
        protected = bool(fence)
        for line in block.splitlines():
            if fence:
                if line == fence:
                    fence = None
            elif re.fullmatch(r"--|/{4,}|\+{4,}|-{4,}|\.{4,}|\|={3,}", line):
                fence = line
                protected = True
            elif line.startswith((" ", "\t")):
                # An indented paragraph can be an undelimited literal.
                protected = True

        # Leave links, attributes, directives, headings and comments intact.
        if not (protected or "[" in block or "]" in block or block.count("`") % 2
                or re.search(r"(?m)^(?:\||=|//|:|\w+::)", block)):
            printed = re.sub(r"`([^`]+)`", print_span, block)
            if printed != block:
                block = (f"ifndef::backend-pdf[]\n{block}\nendif::[]\n"
                         f"ifdef::backend-pdf[]\n{printed}\nendif::[]")
        result.append(block)
    return "\n\n".join(result)


def build(args):
    # Keep the same depth as docs/ so relative source includes still name
    # the checkout's real examples and fixture apps. roc-docs owns publication.
    with tempfile.TemporaryDirectory(prefix="docs-", dir=".") as folder:
        root = Path(folder)
        shutil.copytree("docs", root, dirs_exist_ok=True, symlinks=True)
        for path in root.glob("*.adoc"):
            if path.name != "index.adoc" and not path.is_symlink():
                text = path.read_bytes().decode("utf-8")
                path.write_bytes(print_styles(text).encode("utf-8"))
        return subprocess.call(["roc-docs", "build", "--docs-directory", root.name, *args])


if __name__ == "__main__":
    sys.exit(build(sys.argv[1:]))
