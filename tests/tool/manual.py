"""Check the print-only transformation used by blueprint run docs."""

from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
from docs import print_styles


class PrintStyles(unittest.TestCase):
    def test_only_names_in_print_prose(self):
        web = ("See `Ui.text`, `on_press`, `NSButton` and `src/main.roc`.\n"
               "Type `roc run macos dev`, `--observe`, `True` or `x + y`.")
        pdf = ("See Ui.text, on_press, NSButton and src/main.roc.\n"
               "Type `roc run macos dev`, `--observe`, `True` or `x + y`.")
        self.assertEqual(print_styles(web),
                         f"ifndef::backend-pdf[]\n{web}\nendif::[]\n"
                         f"ifdef::backend-pdf[]\n{pdf}\nendif::[]")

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


if __name__ == "__main__":
    unittest.main()
