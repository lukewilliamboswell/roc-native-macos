"""Stage print typography for roc-docs without changing the web manual."""

import argparse
import os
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
    if (name and re.fullmatch(r"[A-Za-z][A-Za-z0-9]*(?:[._/-][A-Za-z0-9]+)*/?", name)
            and re.search(r"[._/-]|[a-z][A-Z]|[A-Z][A-Z][a-z]|[A-Za-z][0-9]", name)):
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
        # A wrapped list item indents its following lines for readability.
        listing = block.startswith(("* ", ". "))
        for line in block.splitlines():
            if fence:
                if line == fence:
                    fence = None
            elif re.fullmatch(r"--|/{4,}|\+{4,}|-{4,}|\.{4,}|\|={3,}", line):
                fence = line
                protected = True
            elif line.startswith((" ", "\t")) and not (listing and re.match(r"^  \S", line)):
                # An indented paragraph can be an undelimited literal.
                protected = True

        # Leave links, attributes, directives, headings and comments intact.
        if not (protected or block.count("`") % 2
                or re.search(r"(?m)^(?:\||=|//|:|\[|\w+::)", block)):
            # Preserve cross-reference labels, linked API names and attributes.
            printed = re.sub(r"\[[^]]*\]|`([^`]+)`", print_span, block)
            if printed != block:
                block = (f"ifndef::backend-pdf[]\n{block}\nendif::[]\n"
                         f"ifdef::backend-pdf[]\n{printed}\nendif::[]")
        result.append(block)
    return "\n\n".join(result)


# The print contents page shows three levels. Put parts, topics and
# chapters there and retain all section headings in the reader's outline.
# This avoids drawing a long row of dots for every subsection.
TOPICS = {
    "get-started": ("Build an app", "First steps"),
    "windows": ("", "Windows and controls"),
    "files": ("", "Files, services and the desktop"),
    "test": ("", "Testing and distribution"),
    "tool": ("Reference", "App development"),
    "specs": ("", "Testing and measurement"),
    "contributing": ("Work on the platform", "Development workflow"),
    "wire-numbers": ("", "Architecture and releases"),
}
INCLUDE = re.compile(r"(?m)^include::([\w-]+)\.adoc\[leveloffset=\+1\]$")
TITLE = re.compile(r"^(?:\[#([\w-]+)\]\n)?= .+$", re.MULTILINE)
INLINE = re.compile(
    r"`[^`]*`|xref:(?:([\w-]+)\.adoc)?(?:#([\w-]+))?\[|<<([\w-]+)(,|>>)"
)


def markup(text):
    """Exclude listings, literal blocks and comments from structural edits."""
    fence = None
    for line in text.splitlines(keepends=True):
        delimiter = line.rstrip("\r\n")
        if fence:
            if delimiter == fence:
                fence = None
            yield False, line
        elif re.fullmatch(r"--|/{4,}|\+{4,}|-{4,}|\.{4,}", delimiter):
            fence = delimiter
            yield False, line
        else:
            yield not line.startswith(("//", "\t", "    ")), line


def book_links(text, name, titles):
    # roc-docs normally scopes anchors by the chapter at level one. The
    # grouped book has parts at that level, so qualify each anchor here.
    def replace(match):
        if match[0].startswith("`"):
            return match[0]
        chapter, anchor, local, ending = match.groups()
        if local:
            return f"<<book-{name}--{local}{ending}"
        chapter = chapter or name
        anchor = anchor or titles[chapter]
        return f"xref:#book-{chapter}" + (f"--{anchor}" if anchor else "") + "["

    def rewrite(line):
        # With a chapter at level three, the renderer can fit two
        # more levels. Keep deeper subsections at the innermost level.
        line = re.sub(r"^={4,} ", "=== ", line)
        if line.startswith("[#"):
            return re.sub(r"^\[#([\w-]+)\]$", rf"[#book-{name}--\1]", line)
        return INLINE.sub(replace, line)

    return "".join(rewrite(line) if editable else line for editable, line in markup(text))


def print_table_prose(text):
    # Use the same body font for names in descriptions as in paragraphs.
    # Leave isolated code cells, links, literal blocks and row structure
    # alone. The web and Markdown editions use the original table.
    in_table = False
    for editable, line in markup(text):
        if editable and line.rstrip() == "|===":
            in_table = not in_table
        if editable and in_table and line.startswith("| ") and line.count("`") % 2 == 0:
            cells = line.split(" | ")
            for i, cell in enumerate(cells):
                if not re.fullmatch(r"(?:\| )?`[^`]+`\s*", cell):
                    cells[i] = re.sub(r"\[[^]]*\]|`([^`]+)`", print_span, cell)
            line = " | ".join(cells)
        yield line


def print_chapters(index, chapters):
    titles = {}
    for name, source in chapters.items():
        title = TITLE.match(source)
        if not title:
            raise ValueError(f"Expected a chapter title in {name}.adoc")
        titles[name] = title[1]
    book = {}
    for name, source in chapters.items():
        contents = book_links(source, name, titles)
        # Let the renderer name implicit anchors, including duplicates
        # and headings inside backend-specific sections.
        contents = TITLE.sub(lambda m: f"{m[0]}\n:idprefix: book-{name}--", contents, count=1)
        if not titles[name]:
            contents = f"[#book-{name}]\n{contents}"
        book[name] = "".join(print_table_prose(print_styles(contents)))

    def chapter(match):
        name = match[1]
        part, topic = TOPICS.get(name, ("", ""))
        header = f"== {part}\n\n" if part else ""
        if topic:
            header += f"=== {topic}\n\n"
        return header + f"include::{name}.adoc[leveloffset=+3]"

    return INCLUDE.sub(chapter, book_links(index, "index", titles)), book


def web_chapter(text):
    # roc-docs builds both formats together and uses the PDF outline to
    # resolve web links. Preserve the original heading hierarchy in this
    # pass. Only the website and Markdown pages from this pass are used.
    title, _, body = text.partition("\n\n")
    outline = "".join(line for editable, line in markup(body) if editable)
    # Two editions can give the same anchor different headings. The
    # renderer must see the original guards when it selects its outline.
    headings = re.findall(
        r"(?m)^(?:(?:\[#[-\w]+\]\n)?={2,} .+|(?:ifn?def|endif)::[^\n\[]*\[\])$",
        outline,
    )
    return (f"{title}\n\nifndef::backend-pdf[]\n{body}\nendif::[]\n\n"
            "ifdef::backend-pdf[]\n" + "\n\n".join(headings) + "\nendif::[]\n")


def output_directory(name):
    # The renderer now sees only our temporary paths. Apply the same
    # workspace-relative restrictions to the final destination.
    path = Path(name)
    if (re.search(r"[\\:\x00-\x1f\x7f]", name)
            or any(part.lower() in ("", ".", "..", ".git") for part in name.split("/"))
            or path.is_absolute() or path.parts[0].lower() == "docs"
            or any(parent.is_symlink() for parent in (path, *path.parents))):
        raise ValueError("Choose an output directory inside the checkout and outside its sources.")
    return path


def publish(web, output, filename):
    """Install the assembled site as a unit and keep the previous build on failure."""
    output.parent.mkdir(parents=True, exist_ok=True)
    backup = output.with_name(output.name + ".roc-docs-backup")
    if backup.exists() or backup.is_symlink():
        raise FileExistsError(f"Inspect the previous backup at {backup} before rebuilding.")
    previous = output.exists()
    if previous:
        if any(output.iterdir()) and not (output / "site/index.html").is_file():
            raise ValueError(f"{output} already exists and does not contain a manual.")
        output.rename(backup)
    site = output.absolute() / "site"
    pdf = output.absolute() / filename
    try:
        web.rename(output)
        if target := os.environ.get("GITHUB_OUTPUT"):
            with open(target, "a", encoding="utf-8") as job:
                job.write(f"site-directory={site}\npdf-path={pdf}\n")
    except BaseException:
        if not web.exists():
            output.rename(web)
        if previous:
            backup.rename(output)
        raise
    if previous:
        shutil.rmtree(backup)
    print(f"Site: {site}/index.html\nManual: {pdf}")


def build(args):
    # Stage sources beside docs/ so includes still point at the real examples.
    parser = argparse.ArgumentParser(add_help=False)
    parser.add_argument("--output-directory", default=".docs-out")
    parser.add_argument("--pdf-filename", default="manual.pdf")
    options, rest = parser.parse_known_args(args)
    output = output_directory(options.output_directory)
    with tempfile.TemporaryDirectory(prefix="docs-", dir=".") as folder, \
            tempfile.TemporaryDirectory(prefix="editions-", dir=".") as editions:
        root = Path(folder)
        shutil.copytree("docs", root, dirs_exist_ok=True, symlinks=True)

        def read(name):
            path = root / f"{name}.adoc"
            if path.is_symlink():
                raise ValueError(f"Expected a regular file at docs/{path.name}")
            return path.read_text(encoding="utf-8")

        index = read("index")
        chapters = {name: read(name) for name in INCLUDE.findall(index)}
        command = ["roc-docs", "build", "--docs-directory", root.name,
                   "--pdf-filename", options.pdf_filename, *rest]
        # Advertise only paths in the finished build, never a staging directory.
        environment = os.environ.copy()
        environment.pop("GITHUB_OUTPUT", None)

        def render(destination, contents, sources):
            (root / "index.adoc").write_text(contents, encoding="utf-8")
            for name, text in sources.items():
                (root / f"{name}.adoc").write_text(text, encoding="utf-8")
            return subprocess.call([*command, "--output-directory", destination],
                                   env=environment, stdout=subprocess.DEVNULL)

        web = Path(Path(editions).name) / "web"
        paper = web.with_name("print")
        result = render(web, index, {name: web_chapter(text) for name, text in chapters.items()})
        if result:
            return result
        result = render(paper, *print_chapters(index, chapters))
        if result:
            return result
        for location in (Path(), Path("site")):
            path = location / options.pdf_filename
            (paper / path).replace(web / path)
        publish(web, output, options.pdf_filename)
        return 0


if __name__ == "__main__":
    sys.exit(build(sys.argv[1:]))
