#!/usr/bin/env python3
"""Assemble spike/REPORT.md from REPORT.in.md: the bench table from
bench/results/table.md, the parts written last (parts/*.md), and the
preemption table from bench/results/preempt-table.md."""
import pathlib
here = pathlib.Path(__file__).parent
text = (here / "REPORT.in.md").read_text()
table = (here / "bench/results/table.md").read_text()
text = text.replace("<!-- bench-table:begin -->\n<!-- bench-table:end -->", "<!-- bench-table:begin -->\n" + table + "<!-- bench-table:end -->")
for name in ("REPRO", "QUINT", "PREEMPT"):
    part = here / "parts" / (name.lower() + ".md")
    text = text.replace("{{" + name + "}}", part.read_text().strip() if part.exists() else "NOT WRITTEN")
# The preemption section's own table (bench/run-preempt.sh).
preempt_table = here / "bench/results/preempt-table.md"
text = text.replace("{{PREEMPT_TABLE}}", preempt_table.read_text().strip() if preempt_table.exists() else "NOT RUN")
(here / "REPORT.md").write_text(text)
print(len(text), "characters")
