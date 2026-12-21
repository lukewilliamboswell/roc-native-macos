"""Check the print-only transformation used by blueprint run docs."""

import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
from docs import build, output_directory, print_chapters, print_styles, web_chapter


class PrintStyles(unittest.TestCase):
    def test_only_names_in_print_prose(self):
        web = ("See `Ui.text`, `on_press`, `NSButton` and `src/main.roc`.\n"
               "Type `roc run macos dev`, `--observe`, `True` or `x + y`.")
        pdf = ("See Ui.text, on_press, NSButton and src/main.roc.\n"
               "Type `roc run macos dev`, `--observe`, `True` or `x + y`.")
        self.assertEqual(print_styles(web),
                         f"ifndef::backend-pdf[]\n{web}\nendif::[]\n"
                         f"ifdef::backend-pdf[]\n{pdf}\nendif::[]")

    def test_names_in_table_prose_use_the_body_font_only_in_print(self):
        row = "| `Ui.text` | Apply `on_press` to `NSButton`. | `src/main.roc`"
        link = "| `example` | xref:tool.adoc#usage[`Ui.text`] and `Ui.text`."
        table = f'|===\n| Name | Description | Source\n\n{row}\n{link}\n|==='
        listing = f"[source,asciidoc]\n----\n{table}\n----"
        chapter = f"= Tool\n\n[#usage]\n== Usage\n\n{table}\n\n{listing}\n"
        _, book = print_chapters("= Book", {"tool": chapter})
        self.assertIn("| `Ui.text` | Apply on_press to NSButton. | `src/main.roc`", book["tool"])
        self.assertIn("[`Ui.text`] and Ui.text.", book["tool"])
        self.assertIn(listing, book["tool"])
        self.assertIn(table, web_chapter(chapter))

    def test_literal_text_keeps_its_backticks(self):
        for literal in (
            "    roc run `examples/counter/src/main.roc`",
            "\t`Ui.text`",
            "[literal]\n--\nExpected exact code:\n\n`Ui.text`\n\n--",
            "////\n\n`Ui.text`\n\n////",
            "++++\n\n`Ui.text`\n\n++++",
        ):
            with self.subTest(literal=literal):
                prose = "Call `Ui.text`."
                self.assertEqual(print_styles(literal + "\n\n" + prose),
                                 literal + "\n\n" + print_styles(prose))

    def test_code_links_and_structure(self):
        source = """= `Ui.text`
:example: `on_press`

[source,roc]
----
include::../examples/counter/src/main.roc[tag=counter-main]

# example `on_press`
----

....

`Ui.text`

....

[cols="1,2",options="header"]
|===
| Name | Purpose

| `Ui.text` | Draw a label.
|===

xref:ui.adoc#builders[`Ui.text`] and https://example.org/[`on_press`].

ifdef::backend-pdf[]
`Ui.text`
endif::[]
"""
        self.assertEqual(print_styles(source), source)


class ManualEditions(unittest.TestCase):
    index = ("= Manual\n\nxref:get-started.adoc[Start] and xref:tool.adoc[Tool].\n\n"
             "include::get-started.adoc[leveloffset=+1]\n\ninclude::tool.adoc[leveloffset=+1]\n")
    listing = ("[source,asciidoc]\n----\n[#code]\n== Literal\nxref:tool.adoc[Link]\n\n"
               "`Ui.text`\n----")
    chapters = {
        "get-started": ("= Start\n\n[#usage]\n== Usage\n\nSee <<usage>> and <<usage,here>>.\n"
                        "Also xref:tool.adoc#usage[Usage] and `xref:tool.adoc[Tool]`.\n\n" + listing),
        "tool": "[#the-tool]\n= Tool\n\n[#usage]\n== Usage\n\nSee xref:#usage[Usage].",
    }

    def test_book_groups_chapters_and_qualifies_their_links(self):
        index, sources = print_chapters(self.index, self.chapters)
        self.assertIn("== Build an app\n\n=== First steps\n\ninclude::get-started.adoc[leveloffset=+3]", index)
        self.assertIn("xref:#book-get-started[Start] and xref:#book-tool--the-tool[Tool]", index)
        self.assertIn("[#book-get-started]\n= Start", sources["get-started"])
        self.assertIn("[#book-get-started--usage]\n== Usage", sources["get-started"])
        self.assertIn("<<book-get-started--usage>> and <<book-get-started--usage,here>>", sources["get-started"])
        self.assertIn("xref:#book-tool--usage[Usage] and `xref:tool.adoc[Tool]`", sources["get-started"])
        self.assertIn(self.listing, sources["get-started"])
        self.assertIn("[#book-tool--the-tool]\n= Tool", sources["tool"])
        self.assertIn("[#book-tool--usage]\n== Usage\n\nSee xref:#book-tool--usage[Usage]", sources["tool"])

    def test_web_keeps_body_and_only_real_headings_in_the_outline(self):
        for chapter in self.chapters.values():
            title, body = chapter.split("\n\n", 1)
            self.assertEqual(web_chapter(chapter),
                             f"{title}\n\nifndef::backend-pdf[]\n{body}\nendif::[]\n\n"
                             "ifdef::backend-pdf[]\n[#usage]\n== Usage\nendif::[]\n")

    def test_conditional_headings_can_share_a_link(self):
        paper = "ifdef::backend-pdf[]\n[#help]\n== Help on paper\n\nPrinted.\nendif::[]"
        online = "ifndef::backend-pdf[]\n[#help]\n== Help online\n\nOnline.\nendif::[]"
        chapter = f"= Start\n\nSee <<help>>.\n\n{paper}\n\n{online}"
        self.assertTrue(web_chapter(chapter).endswith(
            "ifdef::backend-pdf[]\n"
            "ifdef::backend-pdf[]\n\n[#help]\n== Help on paper\n\nendif::[]\n\n"
            "ifndef::backend-pdf[]\n\n[#help]\n== Help online\n\nendif::[]\nendif::[]\n"))

    def test_implicit_links_and_deep_print_headings(self):
        chapter = ("= Title\n\n== Same\n\n=== Same\n\n==== Example\n\n"
                   "See <<same-2>> or xref:#example[example].\n\n"
                   "ifdef::backend-pdf[]\n== Print appendix\n\n<<print-appendix>>\nendif::[]\n\n"
                   + self.listing)
        _, sources = print_chapters("= Book", {"tool": chapter})
        self.assertIn("= Title\n:idprefix: book-tool--", sources["tool"])
        self.assertIn("\n=== Example\n", sources["tool"])
        self.assertIn("<<book-tool--same-2>> or xref:#book-tool--example[example]", sources["tool"])
        self.assertIn("== Print appendix\n\n<<book-tool--print-appendix>>", sources["tool"])
        self.assertIn(self.listing, sources["tool"])

    def test_output_is_a_relative_build_directory(self):
        self.assertEqual(output_directory("build/manual"), Path("build/manual"))
        for path in ("", "..", "/tmp/out", "docs", "a/.git/manual", "../manual", "a//b", "a:b"):
            with self.subTest(path=path), self.assertRaises(ValueError):
                output_directory(path)
        with tempfile.TemporaryDirectory(dir=".") as folder:
            link = Path(Path(folder).name) / "link"
            link.symlink_to(".", target_is_directory=True)
            with self.assertRaises(ValueError):
                output_directory(str(link / "manual"))

    def test_publish_only_the_complete_book(self):
        def renderer(command, *, env, stdout):
            self.assertNotIn("GITHUB_OUTPUT", env)
            output = Path(command[-1])
            site = output / "site"
            site.mkdir(parents=True)
            (site / "index.html").write_text("new")
            for folder in (output, site):
                (folder / "guide.pdf").write_text(output.name)
            return int(failure == output.name)

        with tempfile.TemporaryDirectory() as folder:
            previous = Path.cwd()
            os.chdir(folder)
            try:
                Path("docs").mkdir()
                Path("docs/index.adoc").write_text(self.index)
                for name, source in self.chapters.items():
                    Path(f"docs/{name}.adoc").write_text(source)
                output = Path(".docs-out")
                (output / "site").mkdir(parents=True)
                (output / "site/index.html").write_text("old site")
                (output / "guide.pdf").write_text("old book")
                args = ["--pdf-filename", "guide.pdf"]
                with patch("docs.subprocess.call", side_effect=renderer):
                    for failure in ("web", "print", "advertise", None):
                        target = "docs" if failure == "advertise" else "job.txt"
                        with self.subTest(failure=failure), patch.dict(os.environ, GITHUB_OUTPUT=target):
                            if failure == "advertise":
                                with self.assertRaises(OSError):
                                    build(args)
                            else:
                                self.assertEqual(build(args), int(bool(failure)))
                            if failure:
                                self.assertEqual((output / "site/index.html").read_text(), "old site")
                                self.assertEqual((output / "guide.pdf").read_text(), "old book")
                                self.assertEqual(set(os.listdir()), {"docs", ".docs-out"})
                self.assertEqual((output / "site/index.html").read_text(), "new")
                self.assertEqual((output / "guide.pdf").read_text(), "print")
                self.assertEqual((output / "site/guide.pdf").read_text(), "print")
                self.assertEqual(Path("job.txt").read_text().splitlines(),
                                 [f"site-directory={output.absolute()}/site", f"pdf-path={output.absolute()}/guide.pdf"])
                self.assertEqual(Path("docs/index.adoc").read_text(), self.index)
            finally:
                os.chdir(previous)


if __name__ == "__main__":
    unittest.main()
