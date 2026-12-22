## `UPSTREAM_COMPILER_BUGS.md` holds everything about a workaround for a
## defect in another project. The code holds only `TODO(name)` marks.
Upstream := [].{

	## One section: its `##` heading, the three lines under it, and whether it
	## is about the compiler, which the sections after `other` are not.
	Section : { heading : Str, name : Str, seen : List(Str), marked : List(Str), compiler : Bool }

	other : Str
	other = "# Other upstream defects"

	## A mark in a tracked file.
	Mark : { path : Str, line : Str, name : Str }

	## The value of one of the lines under a heading.
	field : List(Str), Str -> Str
	field = |lines, label|
		lines.find_first(|line| line.starts_with("- ${label}: ")).map_ok(|line| line.drop_prefix("- ${label}: ").trim()) ?? ""

	## The quoted names or paths in a line, or the plain entries between commas.
	entries : Str -> List(Str)
	entries = |text| text.split_on(",").map(|entry| entry.trim().replace_each("`", "")).drop_if(|entry| entry.is_empty() or entry == "nothing")

	sections : Str -> List(Section)
	sections = |source| {
		var $sections = []
		var $fenced = Bool.False
		var $compiler = Bool.True
		var $heading = ""
		var $lines = []
		for line in source.split_on("\n").append("## ") {
			if line.starts_with("```") {
				$fenced = !$fenced
			} else if $fenced {
				{}
			} else if line.starts_with("## ") or line == Upstream.other {
				if !$heading.is_empty() {
					$sections = $sections.append({
						heading: $heading,
						name: Upstream.entries(Upstream.field($lines, "Name")).first() ?? "",
						seen: Upstream.entries(Upstream.field($lines, "Seen with")),
						marked: Upstream.entries(Upstream.field($lines, "Marked in")),
						compiler: $compiler,
					})
				}
				$lines = []
				if line == Upstream.other {
					$compiler = Bool.False
					$heading = ""
				} else {
					$heading = line.drop_prefix("## ").trim()
				}
			} else if line.starts_with("  ") and !$lines.is_empty() {
				# A list item goes on in the next indented line.
				last = $lines.last() ?? ""
				$lines = $lines.drop_last(1).append("${last} ${line.trim()}")
			} else {
				$lines = $lines.append(line)
			}
		}
		$sections
	}

	## The marks in `git grep -n TODO` output: comment lines that start with
	## `TODO`. Prose that speaks of a `TODO` is not one.
	marks : Str -> { found : List(Mark), problems : List(Str) }
	marks = |listing| {
		var $found = []
		var $problems = []
		for row in listing.split_on("\n") {
			match row.split_first(":") {
				Ok({ before: path, after }) =>
					match after.split_first(":") {
						Ok({ before: line, after: text }) => {
							comment = text.trim()
							words = comment.split_on(" ").drop_if(|word| word.is_empty())
							match words {
								[prefix, word, .. as rest] if Upstream.prefixes.contains(prefix) and word.starts_with("TODO") => {
									name = word.drop_prefix("TODO(").drop_suffix(")")
									if name == "section-name" {
										{}
									} else if rest.is_empty() and word == "TODO(${name})" and !name.is_empty() {
										$found = $found.append({ path, line, name })
									} else {
										$problems = $problems.append("${path}:${line}: write only `TODO(name)`, and put the rest in that section of UPSTREAM_COMPILER_BUGS.md.")
									}
								}
								_ => {}
							}
						}
						Err(_) => {}
					}
				Err(_) => {}
			}
		}
		{ found: $found, problems: $problems }
	}

	prefixes : List(Str)
	prefixes = ["#", "##", "//", "///", ";", ";;", "--"]

	## The Roc version that `Blueprint.roc` pins.
	pinned : Str -> Try(Str, [NoPin])
	pinned = |blueprint|
		match blueprint.split_on("\n").find_first(|line| line.starts_with("tooling = {")) {
			Ok(line) => line.split_on("\"").get(1).map_err(|_| NoPin)
			Err(_) => Err(NoPin)
		}

	## Compare the sections of `source` with the marks in `listing`, and each
	## compiler section with the pinned Roc version `roc`.
	problems : { source : Str, listing : Str, roc : Str } -> List(Str)
	problems = |{ source, listing, roc }| {
		all = Upstream.sections(source)
		{ found, problems: malformed } = Upstream.marks(listing)
		var $problems = malformed
		var $names = []
		for section in all {
			title = "UPSTREAM_COMPILER_BUGS.md, \"${section.heading}\""
			if section.name.is_empty() {
				$problems = $problems.append("${title}: add a `- Name:` line under the heading.")
			} else if $names.contains(section.name) {
				$problems = $problems.append("${title}: another section has the name `${section.name}`.")
			}
			$names = $names.append(section.name)
			if section.seen.is_empty() {
				$problems = $problems.append("${title}: add a `- Seen with:` line that names the versions.")
			} else if section.compiler and !section.seen.contains(roc) {
				$problems = $problems.append("${title}: it does not say whether Roc ${roc} still has the defect. Try the workaround again without it, then delete the section and its marks, or add ${roc} to \"Seen with\".")
			}
			for path in section.marked {
				if !found.any(|mark| mark.name == section.name and mark.path == path) {
					$problems = $problems.append("${title}: ${path} has no `TODO(${section.name})`. Mark the place, or take the file off the list.")
				}
			}
			for mark in found {
				if mark.name == section.name and !section.marked.contains(mark.path) {
					$problems = $problems.append("${title}: add ${mark.path} to \"Marked in\", because line ${mark.line} has `TODO(${section.name})`.")
				}
			}
		}
		for mark in found {
			if !$names.contains(mark.name) {
				$problems = $problems.append("${mark.path}:${mark.line}: UPSTREAM_COMPILER_BUGS.md has no section named `${mark.name}`.")
			}
		}
		$problems
	}
}

example_source : Str
example_source =
	\\# Title
	\\
	\\## A crash
	\\
	\\- Name: `a-crash`
	\\- Seen with: 0.1.0, nightly-1
	\\- Marked in: `a.roc`,
	\\  `b.swift`
	\\
	\\```sh
	\\## not a heading
	\\```
	\\
	\\## A cost
	\\
	\\- Name: `a-cost`
	\\- Seen with: 0.1.0
	\\- Marked in: nothing
	\\
	\\# Other upstream defects
	\\
	\\## A gap
	\\
	\\- Name: `a-gap`
	\\- Seen with: macOS 26.3
	\\- Marked in: `c.py`

example_listing : Str
example_listing = "a.roc:3:\t# TODO(a-crash)\nb.swift:9:    // TODO(a-crash)\nc.py:1:# TODO(a-gap)\ndocs/x.adoc:4:carries a `TODO` that\ndocs/x.adoc:8:# TODO(section-name)\n"

## The sections and marks agree, a list can wrap, fenced text is no heading,
## and only a compiler section needs the Roc version.
expect Upstream.problems({ source: example_source, listing: example_listing, roc: "0.1.0" }) == []

expect
	Upstream.sections(example_source).map(|section| (section.name, section.marked, section.compiler)) == [
		("a-crash", ["a.roc", "b.swift"], Bool.True),
		("a-cost", [], Bool.True),
		("a-gap", ["c.py"], Bool.False),
	]

## A new pin fails every compiler section until someone has tried it again.
expect {
	found = Upstream.problems({ source: example_source, listing: example_listing, roc: "0.2.0" })
	found.len() == 2 and found.all(|problem| problem.contains("Roc 0.2.0"))
}

## Whole entries count: a longer version is not the pinned one.
expect Upstream.problems({ source: example_source, listing: example_listing, roc: "0.1" }).len() == 2

## A mark without a section, a listed file without its mark, a marked file off
## the list, and a mark that says more than the name each fail alone.
expect
	[
		("${example_listing}d.roc:7:# TODO(gone)\n", "d.roc:7: UPSTREAM_COMPILER_BUGS.md has no section named `gone`."),
		(example_listing.replace_each("b.swift:9:    // TODO(a-crash)\n", ""), "b.swift has no `TODO(a-crash)`"),
		("${example_listing}d.roc:7:# TODO(a-cost)\n", "add d.roc to \"Marked in\""),
		("${example_listing}d.roc:7:# TODO: later\n", "d.roc:7: write only `TODO(name)`"),
		("${example_listing}d.roc:7:# TODO(a-cost): later\n", "d.roc:7: write only `TODO(name)`"),
	].all(
		|(listing, part)|
			match Upstream.problems({ source: example_source, listing, roc: "0.1.0" }) {
				[problem] => problem.contains(part)
				_ => Bool.False
			},
	)

expect Upstream.pinned("# x\ntooling = { compiler: \"0.1.0\" }\n") == Ok("0.1.0") and Upstream.pinned("") == Err(NoPin)
