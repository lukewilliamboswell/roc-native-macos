"""Build the manual's site and its three printed books with roc-docs."""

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
# The most bytes of source that roc-docs accepts for one page, with the
# listings that it includes.
# TODO(roc-docs-source-limit)
PAGE_BYTES = 1048576
# The characters that fit on one printed line of a listing.
LISTING_ROW = 87


AUTHORS = "roc-native-macos.pdf"
REFERENCE = "roc-native-macos-reference.pdf"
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


def limit_report(name, size, limit, unit):
    """Say how much of a limit of the renderer is used, and warn close to it."""
    used = size * 100 // limit
    report = f"{name} uses about {used}% of the {limit:,} {unit} that roc-docs accepts."
    if used <= 90:
        return report
    return f"WARNING: {report} Above the limit, the manual does not build."


def runs_report(name, page):
    runs = TextRuns()
    runs.feed(page)
    return limit_report(name, runs.count, PDF_RUNS, "text runs")


LISTING = re.compile(r"(?m)^include::([^\[\n]+)\[(?:tag=([\w-]+))?\]$")
TAG = re.compile(r"\b(tag|end)::([\w-]+)\[\]")


def page_bytes(text, read):
    """The size of a chapter's source with its listings, which `read` gives."""
    def listing(match):
        path, wanted = match.groups()
        source = read(path)
        if not wanted:
            return source
        lines, inside = [], False
        for line in source.splitlines(keepends=True):
            if tag := TAG.search(line):
                if tag[2] == wanted:
                    inside = tag[1] == "tag"
            elif inside:
                lines.append(line)
        return "".join(lines)

    return len(LISTING.sub(listing, text).encode())


def page_report(chapters, read):
    """The same for the site's longest page."""
    sizes = {name: page_bytes(text, read) for name, text in chapters.items()}
    longest = max(sizes, key=sizes.get)
    return limit_report(f"docs/{longest}.adoc", sizes[longest], PAGE_BYTES, "bytes a page")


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
# A chapter whose book does not hold the topic that the site lists it under.
PRINTED_TOPICS = {
    "examples": ("Reference", "App development"),
    "security": ("Build an app", "Testing and distribution"),
}
INCLUDE = re.compile(r"(?m)^include::([\w-]+)\.adoc\[leveloffset=\+1\]$")
TITLE = re.compile(r"^(?:\[#([\w-]+)\]\n)?= (.+)$", re.MULTILINE)
INLINE = re.compile(
    r"`[^`]*`|xref:(?:([\w-]+)\.adoc)?(?:#([\w-]+))?\[|<<([\w-]+)(,|>>)"
)


def fenced(text):
    """Give each line with the delimiter of the block around it, or None."""
    fence = None
    for line in text.splitlines(keepends=True):
        delimiter = line.rstrip("\r\n")
        if fence:
            yield fence, line
            if delimiter == fence:
                fence = None
        else:
            if re.fullmatch(r"--|/{4,}|\+{4,}|-{4,}|\.{4,}", delimiter):
                fence = delimiter
            yield fence, line


def markup(text):
    """Exclude listings, literal blocks and comments from structural edits."""
    for fence, line in fenced(text):
        yield not fence and not line.startswith(("//", "\t", "    ")), line


def header(source, name):
    return re.search(rf"(?m)^:{name}: ([\w-]+)$", source.partition("\n\n")[0])[1]


def book_of(source):
    """App authors have a guide and a reference, by the form of a chapter."""
    if header(source, "audience") != "author":
        return CONTRIBUTORS
    return REFERENCE if header(source, "form") == "reference" else AUTHORS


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
            # The chapter is in another book, so the link goes to the site.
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


def printed_places(index):
    """The part and topic of each chapter in print."""
    places, part, topic = {}, "", ""
    for name in INCLUDE.findall(index):
        new_part, new_topic = PRINTED_TOPICS.get(name) or TOPICS.get(name, ("", ""))
        part, topic = new_part or part, new_topic or topic
        places[name] = (part, topic)
    return places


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

    places = printed_places(index)
    above = ["", ""]

    def chapter(match):
        name = match[1]
        if name not in chapters:
            return ""
        part, topic = places[name]
        headings = f"== {part}\n\n" if part != above[0] else ""
        headings += f"=== {topic}\n\n" if [part, topic] != above else ""
        above[:] = part, topic
        return headings + f"include::{name}.adoc[leveloffset=+3]"

    return INCLUDE.sub(chapter, book_links(index, "index", titles)), book


def topic_headings(name):
    part, topic = TOPICS.get(name, ("", ""))
    return (f"== {part}\n\n" if part else "") + (f"=== {topic}\n\n" if topic else "")


def start_page(index, chapters):
    """List the chapters on the site's first page, because each has its own.

    The outline, which resolves the links between pages, still includes them.
    """
    names = INCLUDE.findall(index)
    links = []
    for name in names:
        anchor, title = TITLE.match(chapters[name]).groups()
        if headings := topic_headings(name):
            links.append(f"\n{headings}")
        links.append(f"* xref:{name}.adoc" + (f"#{anchor}" if anchor else "") + f"[{title}]\n")
    outline = "\n\n".join(match[0] for match in INCLUDE.finditer(index))
    listed = (f"ifndef::backend-pdf[]\n{''.join(links)}endif::[]\n\n"
              f"ifdef::backend-pdf[]\n{outline}\nendif::[]")
    first, last = INCLUDE.search(index).start(), [*INCLUDE.finditer(index)][-1].end()
    return index[:first] + listed + index[last:]


def titled_index(index, title):
    return index.replace("= roc-native-macos\n", f"= {title}\n", 1)


EVIDENCE = re.compile(r'\[specs="([^"\[\]]+)"\]|\[stage=([a-z][a-z-]*)\]')
# What starts out as evidence, whether or not it is written correctly.
LIKE_EVIDENCE = re.compile(r"\[[^\]]*\b(?:specs?|stages?)\b\s*=|\[\s*(?:specs?|stages?)\b", re.IGNORECASE)
OLD_EVIDENCE = re.compile(r"//+\s*(?:specs?|stages?)\s*:", re.IGNORECASE)
# AsciiDoc's own names for a block's style and attributes.
STYLES = set("""source listing literal stem latexmath asciimath verse quote pass comment example open
    sidebar abstract partintro normal horizontal qanda glossary bibliography discrete float appendix
    preface colophon dedication index NOTE TIP IMPORTANT WARNING CAUTION arabic decimal loweralpha
    upperalpha lowerroman upperroman lowergreek disc circle square none unstyled mermaid""".split())
NAMES = set("""id role options opts title caption reftext subs style cols width frame grid stripes format
    separator orientation language lang linenums start highlight indent attribution citetitle align
    valign float height alt link window scale level tablepcwidth textlabels labelwidth itemwidth
    reversed notitle""".split())


def unknown_attribute(line):
    """The name in a block's attribute line that AsciiDoc does not have, or None."""
    content = line[1:-1].strip()
    if re.fullmatch(r"\[[\w:.-]+(?:,.*)?\]", content):
        return None
    for number, part in enumerate(re.findall(r'(?:"[^"]*"|[^,"])+', content)):
        name, named, _ = part.partition("=")
        name = name.strip()
        if named and not re.search(r'[#.%"]', name):
            if name not in NAMES:
                return name
        elif number == 0:
            style = re.split(r"[#.%]", name)[0]
            if style and style not in STYLES:
                return style
    return None


def read_evidence(text):
    """Find the tests that a chapter names, and each mistake in how it does.

    Both the site and the check rely on this, so they cannot disagree. Each
    find is (line, the line of its section's heading or 0, "specs" or
    "stage", the names). Each mistake is (line, what to do).
    """
    found, mistakes, waiting = [], [], []
    section = 0
    before = ""
    attributes = False
    for number, (fence, line) in enumerate([*fenced(text), (None, "")], 1):
        line = line.rstrip()
        attribute = not fence and line.startswith("[") and line.endswith("]")
        if fence and (fence == "--" or fence[0] == "/") and LIKE_EVIDENCE.match(line.strip()):
            mistakes.append((number, "Name the tests outside the block, because nothing reads them in it."))
        elif not fence and OLD_EVIDENCE.match(line.strip()):
            mistakes.append((number, 'Name the tests in a [specs="PATH"] or [stage=NAME] attribute, because nothing reads a comment.'))
        elif attribute and (evidence := EVIDENCE.fullmatch(line)):
            kind, names = ("specs", evidence[1].split(",")) if evidence[1] else ("stage", [evidence[2]])
            names = [name.strip() for name in names]
            if not all(names) or len(set(names)) < len(names):
                mistakes.append((number, "Name each spec once, with one comma between two."))
            elif before and not attributes:
                mistakes.append((number, "Leave a blank line above the attribute."))
            else:
                waiting.append((number, kind, names))
        elif not fence and LIKE_EVIDENCE.match(line.strip()):
            mistakes.append((number, 'Write the tests as [specs="PATH, PATH"] or [stage=NAME], alone on a line.'))
        elif attribute and (name := unknown_attribute(line)):
            mistakes.append((number, f"AsciiDoc has no block attribute or style named {name}."))
        if not attribute:
            if not line or not fence and line.startswith("//"):
                mistakes += [(at, "Put the attribute directly above the heading or block that it belongs to.")
                             for at, _, _ in waiting]
            else:
                if not fence and line.startswith("== "):
                    section = number
                found += [(at, section, kind, names) for at, kind, names in waiting]
            waiting.clear()
        attributes = attribute
        before = line
    return found, sorted(mistakes)


def chapter_evidence(name, text):
    """The same for one file. The index is no chapter, so it shows no tests."""
    found, mistakes = read_evidence(text)
    if name == "index":
        mistakes += [(at, "Name the tests in a chapter, because the index does not show them.") for at, *_ in found]
        found = []
    return found, mistakes


def show_evidence(name, text):
    """End each section with a line for the tests that it names."""
    found, mistakes = chapter_evidence(name, text)
    if mistakes:
        raise ValueError("\n".join(f"docs/{name}.adoc:{line}: {message}" for line, message in mistakes))
    tests = {}
    for _, section, kind, names in found:
        for test in names:
            shown = (f"link:{{source}}/{test}[`{test}`]" if kind == "specs" else
                     f"the `{test}` stage of xref:conventions.adoc#the-check-gate[the check gate]")
            tests.setdefault(section, {})[shown] = None
    evidence = {line for line, _, _, _ in found}
    lines, attributes = [], []
    section = 0

    def end_section():
        if named := list(tests.get(section, ())):
            if lines[-1].strip():
                lines.append("\n" if lines[-1].endswith("\n") else "\n\n")
            lines.append(f"Tested by {', '.join(named[:-1])}{' and ' * (len(named) > 1)}{named[-1]}.\n\n")

    for number, (editable, line) in enumerate(markup(text), 1):
        if number in evidence:
            continue
        if editable and line.startswith("[") and line.rstrip().endswith("]"):
            attributes.append(line)
            continue
        if editable and line.startswith("== "):
            end_section()
            section = number
        lines += [*attributes, line]
        attributes.clear()
    lines += attributes
    end_section()
    if tests:
        # Evidence names many files, so a chapter has their address once.
        lines.insert(lines.index("\n"), f":source: {REPOSITORY}/blob/main\n")
    return "".join(lines)


def print_evidence():
    """List every chapter's tests and mistakes for the check, one a line."""
    for path in sorted(Path("docs").glob("*.adoc")):
        found, mistakes = chapter_evidence(path.stem, path.read_text(encoding="utf-8"))
        for line, section, kind, names in found:
            for name in names:
                print(path.as_posix(), line, section, kind, name, sep="\t")
        for line, message in mistakes:
            print(path.as_posix(), line, 0, "mistake", message, sep="\t")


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
    books = [output.absolute() / name for name in (AUTHORS, REFERENCE, CONTRIBUTORS)]
    try:
        web.rename(output)
        if target := os.environ.get("GITHUB_OUTPUT"):
            with open(target, "a", encoding="utf-8") as job:
                job.write(f"site-directory={site}\npdf-path={books[0]}\nreference-pdf-path={books[1]}\n"
                          f"contributors-pdf-path={books[2]}\n")
    except BaseException:
        if not web.exists():
            output.rename(web)
        if previous:
            backup.rename(output)
        raise
    if previous:
        shutil.rmtree(backup)
    print(f"Site: {site}/index.html\nGuide for app authors: {books[0]}\n"
          f"Reference for app authors: {books[1]}\nFor contributors: {books[2]}")


REPOSITORY = "https://github.com/lukewilliamboswell/roc-native-macos"
SITE = "https://lukewilliamboswell.github.io/roc-native-macos/"
# The published manual's settings. The check renders with the same ones.
PUBLISHED = ["--workspace", ".", "--pdf-image-dpi", "72", "--site-url", SITE,
             "--repository-url", REPOSITORY]


def build(args):
    # Stage sources beside docs/ so includes still point at the real examples.
    parser = argparse.ArgumentParser(add_help=False)
    parser.add_argument("--output-directory", default=".docs-out")
    parser.add_argument("--evidence", action="store_true")
    options, rest = parser.parse_known_args(args)
    if options.evidence:
        print_evidence()
        return 0
    output = output_directory(options.output_directory)
    with tempfile.TemporaryDirectory(prefix="docs-", dir=".") as web_docs, \
            tempfile.TemporaryDirectory(prefix="docs-", dir=".") as author_docs, \
            tempfile.TemporaryDirectory(prefix="docs-", dir=".") as reference_docs, \
            tempfile.TemporaryDirectory(prefix="docs-", dir=".") as contributor_docs, \
            tempfile.TemporaryDirectory(prefix="editions-", dir=".") as editions:
        def read(name):
            path = Path("docs") / f"{name}.adoc"
            if path.is_symlink():
                raise ValueError(f"Expected a regular file at docs/{path.name}")
            return path.read_text(encoding="utf-8")

        index = show_evidence("index", read("index"))
        chapters = {name: show_evidence(name, read(name)) for name in INCLUDE.findall(index)}
        # Advertise only paths in the finished build, never a staging directory.
        environment = os.environ.copy()
        environment.pop("GITHUB_OUTPUT", None)

        def render(folder, destination, contents, sources):
            root = Path(folder)
            shutil.copytree("docs", root, dirs_exist_ok=True, symlinks=True)
            (root / "index.adoc").write_text(contents, encoding="utf-8")
            # The renderer reads every chapter that is there, so leave out those
            # of the other books.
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

        # Each chapter's header names its readers and form, and those decide its book.
        books = {
            AUTHORS: (author_docs, index, {}),
            REFERENCE: (reference_docs, titled_index(index, "roc-native-macos reference"), {}),
            CONTRIBUTORS: (contributor_docs, titled_index(index, "Work on roc-native-macos"), {}),
        }
        for name, text in chapters.items():
            books[book_of(text)][2][name] = text
        # Each edition can hold a fault that the others do not, so all are
        # built, at the same time.
        web = Path(Path(editions).name) / "web"
        with ThreadPoolExecutor() as pool:
            results = [
                pool.submit(render, web_docs, web, start_page(index, chapters),
                            {name: web_chapter(text) for name, text in chapters.items()}),
                *(pool.submit(render, folder, web.with_name(book), *print_chapters(opening, own))
                  for book, (folder, opening, own) in books.items()),
            ]
        if failed := next((job.result() for job in results if job.result()), 0):
            return failed
        reports = [page_report(chapters, lambda path: (Path("docs") / path).read_text(encoding="utf-8"))]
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
