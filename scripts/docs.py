"""Build the manual's site and its two printed books with roc-docs."""

import argparse
from concurrent.futures import ThreadPoolExecutor
from html.parser import HTMLParser
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile


# The most text runs that roc-docs accepts in one PDF.
# TODO(roc-docs-run-limit)
PDF_RUNS = 16384
# The characters that fit on one printed line of a listing.
LISTING_ROW = 87


AUTHORS = "roc-native-macos.pdf"
CONTRIBUTORS = "roc-native-macos-contributors.pdf"


class TextRuns(HTMLParser):
    """Count a book's text runs from its page, to about 2%.

    Each stretch of text in one style is a run, as is each list marker and
    each printed line of a listing. The contents page is left out.
    """

    def __init__(self):
        super().__init__()
        self.count = 0
        self.text = ""
        self.inside = self.listing = self.anchor = False

    def end_run(self):
        self.count += bool(self.text.strip())
        self.text = ""

    def handle_starttag(self, tag, attrs):
        self.inside |= tag == "main"
        if self.inside and not self.listing:
            self.end_run()
            self.count += tag == "li"
            self.listing = tag == "pre"
            self.anchor = dict(attrs).get("class") == "anchor"

    def handle_endtag(self, tag):
        if tag == "pre":
            for line in filter(str.strip, self.text.splitlines()):
                self.count += -(-len(line.expandtabs(4)) // LISTING_ROW)
            self.text = ""
            self.listing = False
        elif self.inside and not self.listing:
            self.end_run()
            self.anchor = False
        self.inside &= tag != "main"

    def handle_data(self, data):
        if self.inside and not self.anchor:
            self.text += data


def runs_report(name, page):
    """Say how much of the renderer's limit a book uses, and warn close to it."""
    runs = TextRuns()
    runs.feed(page)
    used = runs.count * 100 // PDF_RUNS
    report = f"{name} uses about {used}% of the {PDF_RUNS:,} text runs that roc-docs accepts."
    if used <= 90:
        return report
    return f"WARNING: {report} Above the limit, the manual does not build."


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


def audience(source):
    header = source.partition("\n\n")[0]
    return re.search(r"(?m)^:audience: (\w+)$", header)[1]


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
        if chapter not in titles:
            # The chapter is in the other book, so the link goes to the site.
            return f"link:{SITE}{chapter}.html" + (f"#{anchor}" if anchor else "") + "["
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
        book[name] = contents

    def chapter(match):
        name = match[1]
        if name not in chapters:
            return ""
        part, topic = TOPICS.get(name, ("", ""))
        header = f"== {part}\n\n" if part else ""
        if topic:
            header += f"=== {topic}\n\n"
        return header + f"include::{name}.adoc[leveloffset=+3]"

    return INCLUDE.sub(chapter, book_links(index, "index", titles)), book


def contributors_index(index):
    return index.replace("= roc-native-macos\n", "= Work on roc-native-macos\n", 1)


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


def publish(web, output):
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
    books = [output.absolute() / name for name in (AUTHORS, CONTRIBUTORS)]
    try:
        web.rename(output)
        if target := os.environ.get("GITHUB_OUTPUT"):
            with open(target, "a", encoding="utf-8") as job:
                job.write(f"site-directory={site}\npdf-path={books[0]}\ncontributors-pdf-path={books[1]}\n")
    except BaseException:
        if not web.exists():
            output.rename(web)
        if previous:
            backup.rename(output)
        raise
    if previous:
        shutil.rmtree(backup)
    print(f"Site: {site}/index.html\nFor app authors: {books[0]}\nFor contributors: {books[1]}")


SITE = "https://lukewilliamboswell.github.io/roc-native-macos/"
# The published manual's settings. The check renders with the same ones.
PUBLISHED = ["--workspace", ".", "--pdf-image-dpi", "72", "--site-url", SITE,
             "--repository-url", "https://github.com/lukewilliamboswell/roc-native-macos"]


def build(args):
    # Stage sources beside docs/ so includes still point at the real examples.
    parser = argparse.ArgumentParser(add_help=False)
    parser.add_argument("--output-directory", default=".docs-out")
    options, rest = parser.parse_known_args(args)
    output = output_directory(options.output_directory)
    with tempfile.TemporaryDirectory(prefix="docs-", dir=".") as web_docs, \
            tempfile.TemporaryDirectory(prefix="docs-", dir=".") as author_docs, \
            tempfile.TemporaryDirectory(prefix="docs-", dir=".") as contributor_docs, \
            tempfile.TemporaryDirectory(prefix="editions-", dir=".") as editions:
        def read(name):
            path = Path("docs") / f"{name}.adoc"
            if path.is_symlink():
                raise ValueError(f"Expected a regular file at docs/{path.name}")
            return path.read_text(encoding="utf-8")

        index = read("index")
        chapters = {name: read(name) for name in INCLUDE.findall(index)}
        # Advertise only paths in the finished build, never a staging directory.
        environment = os.environ.copy()
        environment.pop("GITHUB_OUTPUT", None)

        def render(folder, destination, contents, sources):
            root = Path(folder)
            shutil.copytree("docs", root, dirs_exist_ok=True, symlinks=True)
            (root / "index.adoc").write_text(contents, encoding="utf-8")
            # The renderer reads every chapter that is there, so leave out those
            # of the other book.
            for name in chapters:
                chapter = root / f"{name}.adoc"
                if name in sources:
                    chapter.write_text(sources[name], encoding="utf-8")
                else:
                    chapter.unlink()
            return subprocess.call(["roc-docs", "build", "--docs-directory", root.name,
                                    "--pdf-filename", AUTHORS, *PUBLISHED, *rest,
                                    "--output-directory", destination],
                                   env=environment, stdout=subprocess.DEVNULL)

        # Each chapter's header names its readers, and that decides its book.
        books = {AUTHORS: (author_docs, index, {}), CONTRIBUTORS: (contributor_docs, contributors_index(index), {})}
        for name, text in chapters.items():
            books[AUTHORS if audience(text) == "author" else CONTRIBUTORS][2][name] = text
        # Each edition can hold a fault that the others do not, so all are
        # built, at the same time.
        web = Path(Path(editions).name) / "web"
        with ThreadPoolExecutor() as pool:
            results = [
                pool.submit(render, web_docs, web, index,
                            {name: web_chapter(text) for name, text in chapters.items()}),
                *(pool.submit(render, folder, web.with_name(book), *print_chapters(opening, own))
                  for book, (folder, opening, own) in books.items()),
            ]
        if failed := next((job.result() for job in results if job.result()), 0):
            return failed
        reports = []
        for book in books:
            paper = web.with_name(book)
            # The first page of the site holds the whole book.
            reports.append(runs_report(book, (paper / "site/index.html").read_text(encoding="utf-8")))
            for location in (Path(), Path("site")):
                (paper / location / AUTHORS).replace(web / location / book)
        publish(web, output)
        print("\n".join(reports))
        return 0


if __name__ == "__main__":
    sys.exit(build(sys.argv[1:]))
