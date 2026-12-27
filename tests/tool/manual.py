"""Check how `blueprint run docs` prepares the site and the printed books."""

from contextlib import redirect_stdout
import io
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
from docs import (AUTHORS, CONTRIBUTORS, LISTING_ROW, PAGE_BYTES, PDF_RUNS, REFERENCE, TextRuns, book_of, build, output_directory,
                  page_bytes, page_report, print_chapters, read_evidence, runs_report, show_evidence, start_page,
                  web_chapter)


class Evidence(unittest.TestCase):
    chapter = ("= Title\n\n[specs=\"examples/a/x.scm, examples/a/y.scm\"]\n[#one]\n== One\n\nText.\n\n"
               "[specs=\"examples/a/y.scm\"]\n[source,roc]\n----\n[stage=build]\n----\n\n"
               "[stage=models]\n[#two]\n== Two\n\nEnd.")

    def test_each_section_ends_with_its_tests(self):
        shown = show_evidence("title", self.chapter)
        link = "link:{{source}}/examples/a/{0}.scm[`examples/a/{0}.scm`]"
        self.assertIn(f"----\n\nTested by {link.format('x')} and {link.format('y')}.\n\n[#two]\n== Two", shown)
        self.assertIn("----\n[stage=build]\n----", shown)
        self.assertNotIn("[specs=", shown)
        self.assertTrue(shown.startswith(
            "= Title\n:source: https://github.com/lukewilliamboswell/roc-native-macos/blob/main\n\n"))
        self.assertTrue(shown.endswith(
            "End.\n\nTested by the `models` stage of xref:conventions.adoc#the-check-gate[the check gate].\n\n"))

    def test_finds_each_test_with_the_line_of_its_section(self):
        found, mistakes = read_evidence(self.chapter)
        self.assertEqual(found, [(3, 5, "specs", ["examples/a/x.scm", "examples/a/y.scm"]),
                                 (9, 5, "specs", ["examples/a/y.scm"]), (15, 17, "stage", ["models"])])
        self.assertEqual(mistakes, [])
        # A test before the first section belongs to the chapter, and is shown there.
        opening = "= Title\n\n[stage=pins]\nOpening.\n\n[#one]\n== One\n\nText.\n"
        self.assertEqual(read_evidence(opening), ([(3, 0, "stage", ["pins"])], []))
        self.assertIn("Opening.\n\nTested by the `pins` stage", show_evidence("title", opening))

    def test_refuses_what_nothing_would_read(self):
        write, unknown = "Write the tests as", "AsciiDoc has no block attribute or style named"
        above, comment = "Put the attribute directly above", "nothing reads a comment"
        # Each mistake stands in a section that has good evidence too.
        for line, wrong, message in (
            (11, '[spec="x.scm"]\nText.', write), (11, "[Stage=nope]\nText.", write),
            (11, "[#i,stage=nope]\nText.", write), (11, "[#i]\n[stage=]\nText.", None),
            (11, "[stage=no pe]\nText.", write), (11, "[specs=x.scm]\nText.", write),
            (11, "[source,roc,stage=pins]\n----\n----", write), (11, " [stage=pins]\nText.", write),
            (11, "[stage=pins] Text.", write), (11, '[specs="a.scm, a.scm"]\nText.', "Name each spec once"),
            (11, '[specs="a.scm,"]\nText.', "Name each spec once"),
            (11, "// spec: x.scm", comment), (11, "//stage: pins", comment), (11, "// Specs: x.scm\nText.", comment),
            (11, "[stage=pins]\n\n[#two]\n== Two", above), (11, "[stage=pins]\n// Note.\nText.", above),
            (11, "[stage=pins]", above), (12, "Text.\n[stage=pins]\n[#two]\n== Two", "Leave a blank line"),
            (12, "--\n[stage=pins]\nText.\n--", "outside the block"), (12, "////\n[stage=pins]\n////", "outside the block"),
            (11, "[rolle=lead]\nText.", f"{unknown} rolle"), (11, "[sorce,roc]\n----\n----", f"{unknown} sorce"),
            (11, "[role=lead,colls=2]\nText.", f"{unknown} colls"),
        ):
            chapter = f"= Title\n\nOpening.\n\n[stage=scripts]\n[#one]\n== One\n\nText.\n\n{wrong}\n"
            with self.subTest(wrong=wrong):
                _, mistakes = read_evidence(chapter)
                self.assertEqual([at for at, _ in mistakes], [line + (message is None)])
                self.assertIn(message or write, mistakes[0][1])
                with self.assertRaisesRegex(ValueError, rf"docs/title\.adoc:{line + (message is None)}: "):
                    show_evidence("title", chapter)

    def test_the_index_names_no_tests(self):
        with self.assertRaisesRegex(ValueError, r"docs/index\.adoc:3: Name the tests in a chapter"):
            show_evidence("index", "= Manual\n\n[stage=pins]\nText.\n")

    def test_accepts_what_asciidoc_has(self):
        for line in ("[source,roc]", "[source,shell,subs=\"attributes+\"]", '[cols="1,3",options="header"]', "[.lead]",
                     "[#id.role%option]", "[quote, A person, A book]", "[NOTE]", "[mermaid]", "[[old-id]]", "[%autowidth,cols=2*]", "[]"):
            with self.subTest(line=line):
                self.assertEqual(read_evidence(f"= Title\n\n{line}\nText.\n"), ([], []))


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

    def test_links_into_the_other_book_go_to_the_site(self):
        index, sources = print_chapters(self.index, {"get-started": self.chapters["get-started"]})
        site = "link:https://lukewilliamboswell.github.io/roc-native-macos/tool.html"
        self.assertIn(f"xref:#book-get-started[Start] and {site}[Tool]", index)
        self.assertNotIn("include::tool.adoc", index)
        self.assertIn(f"Also {site}#usage[Usage] and `xref:tool.adoc[Tool]`", sources["get-started"])

    def test_audience_and_form_decide_the_book(self):
        for audience, form, book in (("author", "how-to", AUTHORS), ("author", "tutorial", AUTHORS),
                                     ("author", "reference", REFERENCE), ("contributor", "reference", CONTRIBUTORS),
                                     ("maintainer", "how-to", CONTRIBUTORS)):
            with self.subTest(audience=audience, form=form):
                self.assertEqual(book_of(f"= Title\n:form: {form}\n:audience: {audience}\n\nText."), book)

    def test_a_book_names_the_topic_of_each_chapter_it_holds(self):
        names = ("get-started", "test", "examples", "tool", "security")
        outline = "".join(f"include::{name}.adoc[leveloffset=+1]\n\n" for name in names)
        for held, expected in (
            # Security stays with the chapters before it, without the reference.
            (("test", "security"), r"== Build an app\s+=== Testing and distribution\s+include::test\S+\s+include::security"),
            # The examples are the first chapter of the reference.
            (("examples", "tool"), r"== Reference\s+=== App development\s+include::examples\S+\s+include::tool"),
        ):
            with self.subTest(held=held):
                index, _ = print_chapters("= Book\n\n" + outline, {name: "= Title\n\nText." for name in held})
                self.assertRegex(index, expected)

    def test_the_first_page_lists_the_chapters_and_outlines_them(self):
        page = start_page(self.index + "\nEnd.", self.chapters)
        listed, outline = page.split("ifdef::backend-pdf[]\n")
        self.assertIn("ifndef::backend-pdf[]\n\n== Build an app\n\n=== First steps\n\n"
                      "* xref:get-started.adoc[Start]\n", listed)
        self.assertIn("* xref:tool.adoc#the-tool[Tool]\nendif::[]", listed)
        self.assertNotIn("include::", listed)
        self.assertEqual(outline, "include::get-started.adoc[leveloffset=+1]\n\n"
                                  "include::tool.adoc[leveloffset=+1]\nendif::[]\n\nEnd.")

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
            chapters = [name for name in self.chapters
                        if f"include::{name}.adoc" in Path(command[3], "index.adoc").read_text()]
            for folder in (output, site):
                (folder / AUTHORS).write_text(f"{output.name}: {chapters}")
            return int(failure == output.name)

        with tempfile.TemporaryDirectory() as folder:
            previous = Path.cwd()
            os.chdir(folder)
            try:
                Path("docs").mkdir()
                Path("docs/index.adoc").write_text(self.index)
                for name, source in self.chapters.items():
                    reader = "author" if name == "get-started" else "contributor"
                    Path(f"docs/{name}.adoc").write_text(
                        source.replace("\n\n", f"\n:form: how-to\n:audience: {reader}\n\n", 1))
                output = Path(".docs-out")
                (output / "site").mkdir(parents=True)
                (output / "site/index.html").write_text("old site")
                (output / AUTHORS).write_text("old book")
                with patch("docs.subprocess.call", side_effect=renderer):
                    for failure in ("web", AUTHORS, REFERENCE, CONTRIBUTORS, "advertise", None):
                        target = "docs" if failure == "advertise" else "job.txt"
                        with self.subTest(failure=failure), patch.dict(os.environ, GITHUB_OUTPUT=target), \
                                redirect_stdout(io.StringIO()):
                            if failure == "advertise":
                                with self.assertRaises(OSError):
                                    build([])
                            else:
                                self.assertEqual(build([]), int(bool(failure)))
                            if failure:
                                self.assertEqual((output / "site/index.html").read_text(), "old site")
                                self.assertEqual((output / AUTHORS).read_text(), "old book")
                                self.assertEqual(set(os.listdir()), {"docs", ".docs-out"})
                self.assertEqual((output / "site/index.html").read_text(), "new")
                for book, held in ((AUTHORS, ["get-started"]), (REFERENCE, []), (CONTRIBUTORS, ["tool"])):
                    for folder in (output, output / "site"):
                        self.assertEqual((folder / book).read_text(), f"{book}: {held}")
                self.assertEqual(Path("job.txt").read_text().splitlines(),
                                 [f"site-directory={output.absolute()}/site", f"pdf-path={output.absolute()}/{AUTHORS}",
                                  f"reference-pdf-path={output.absolute()}/{REFERENCE}",
                                  f"contributors-pdf-path={output.absolute()}/{CONTRIBUTORS}"])
                self.assertEqual(Path("docs/index.adoc").read_text(), self.index)
            finally:
                os.chdir(previous)


class PageLimit(unittest.TestCase):
    def test_counts_a_chapter_with_its_listings(self):
        files = {"a.roc": "one\n# tag::part[]\ntwo\n# tag::inner[]\nthree\n# end::inner[]\n# end::part[]\nfour"}
        for include, listing in (("a.roc[tag=part]", "two\nthree\n"), ("a.roc[]", files["a.roc"])):
            with self.subTest(include=include):
                self.assertEqual(page_bytes(f"= É\n\ninclude::{include}\n", files.get),
                                 len(f"= É\n\n{listing}\n".encode()))

    def test_reports_the_longest_chapter(self):
        report = lambda size: page_report({"short": "x", "long": "x" * size}, None)
        self.assertEqual(report(PAGE_BYTES // 2),
                         "docs/long.adoc uses about 50% of the 1,048,576 bytes a page that roc-docs accepts.")
        self.assertIn("WARNING: docs/long.adoc uses about 95%", report(PAGE_BYTES * 951 // 1000))


class PdfLimit(unittest.TestCase):
    def test_counts_runs_as_the_renderer_does(self):
        for body, runs in (
            ("<p>Call <code>Ui.text</code> once.</p>", 3),
            ('<h2>Title<a class="anchor" href="#t">§</a></h2>', 1),
            ("<ul><li>One</li><li><p>Two</p></li></ul>", 4),
            (f"<pre><code>a <span>b</span>\n\n{'x' * (LISTING_ROW + 1)}\n</code></pre>", 3),
        ):
            with self.subTest(body=body):
                counter = TextRuns()
                counter.feed(f"<nav>Skipped</nav><main>{body}</main><p>Skipped</p>")
                self.assertEqual(counter.count, runs)

    def test_warns_above_nine_tenths(self):
        page = lambda runs: "<main>" + "<p>x</p>" * runs + "</main>"
        self.assertEqual(runs_report("a.pdf", page(PDF_RUNS // 2)),
                         "a.pdf uses about 50% of the 16,384 text runs that roc-docs accepts.")
        self.assertNotIn("WARNING", runs_report("a.pdf", page(PDF_RUNS * 9 // 10)))
        self.assertIn("WARNING: a.pdf uses about 95% of the 16,384", runs_report("a.pdf", page(PDF_RUNS * 951 // 1000)))


if __name__ == "__main__":
    unittest.main()
