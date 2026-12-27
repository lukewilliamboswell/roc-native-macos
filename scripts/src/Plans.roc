## The list of planned work, plans/README.md, against the plan files. Its
## totals are generated from its rows.
Plans := [].{
	readme : Str
	readme = "plans/README.md"

	## The list with the totals that its rows give: the headline and the table
	## of milestones.
	update : Str -> Str
	update = |text| {
		found = rows(text)
		lines = text.split_on("\n")
		# A milestone has a line in the table, and later a heading of its own.
		Str.join_with(lines.map(|line| headline(line, found) ?? (milestone(line, found) ?? line)), "\n")
	}

	## Every problem in the list, each one sentence. `files` are the Markdown
	## files under plans/. A spike has none of its own work to list.
	check : { text : Str, files : List(Str) } -> List(Str)
	check = |{ text, files }| {
		listed = rows(text)
		paths = listed.map(|row| row.path)
		plans = files.drop_if(|path| path == Plans.readme or path.starts_with("plans/spike/"))
		lines = text.split_on("\n")
		gone = paths.drop_if(|path| plans.contains(path)).map(|path| "${Plans.readme} has a row for ${path}, which does not exist.")
		unlisted = plans.drop_if(|path| paths.contains(path)).map(|path| "${path} has no row in ${Plans.readme}.")
		repeated = paths.map_with_index(|path, index| if (paths.take_first(index).contains(path)) ["${Plans.readme} has more than one row for ${path}."] else []).join()
		numbers = listed.map(|row| row.number)
		reused = numbers.map_with_index(|number, index| if (numbers.take_first(index).contains(number)) ["${Plans.readme} has more than one row with the number ${number}."] else []).join()
		unsized = listed.drop_if(|row| ["S", "M", "L"].contains(row.size)).map(|row| "The row for ${row.path} in ${Plans.readme} needs the size S, M or L.")
		untitled = if (lines.any(|line| headline(line, listed).is_ok())) [] else ["${Plans.readme} needs a line that begins with its totals, such as `3 plans: 1 small, 1 medium, 1 large.`"]
		missing = milestones(text).drop_if(|number| lines.any(|line| milestone(line, []).is_ok() and line.starts_with("| ${number}. "))).map(|number| "Milestone ${number} has no line in the table of milestones in ${Plans.readme}.")
		broken = gone.concat(unlisted).concat(repeated).concat(reused).concat(unsized).concat(untitled).concat(missing)
		# Totals of a wrong list would be wrong as well.
		if (!broken.is_empty()) broken else if (Plans.update(text) == text) [] else ["The totals in ${Plans.readme} are not those of its rows, so run `blueprint run check -- manual --update`."]
	}
}

Row : { milestone : Str, number : Str, path : Str, size : Str }

## The number of a heading such as `### 3. Services`.
heading : Str -> Try(Str, [NoMilestone])
heading = |line| match line.drop_prefix("### ").split_first(". ") {
	Ok({ before, .. }) if line.starts_with("### ") and U64.from_str(before).is_ok() => Ok(before)
	_ => Err(NoMilestone)
}

milestones : Str -> List(Str)
milestones = |text| text.split_on("\n").keep_oks(heading)

rows : Str -> List(Row)
rows = |text| {
	var $milestone = ""
	var $rows = []
	for line in text.split_on("\n") {
		if line.starts_with("#") {
			$milestone = heading(line) ?? ""
		} else if !$milestone.is_empty() and line.starts_with("|") {
			match line.split_first("](") {
				Ok({ before, after }) => match after.split_first(")") {
					Ok({ before: link, after: rest }) => {
						# The number comes before the link, the area and then the size after it.
						$rows = $rows.append({ milestone: $milestone, number: (before.split_on("|").get(1) ?? "").trim(), path: "plans/${link}", size: (rest.split_on("|").get(2) ?? "").trim() })
					}
					Err(_) => {}
				}
				Err(_) => {}
			}
		}
	}
	$rows
}

counts : List(Row) -> { all : Str, small : Str, medium : Str, large : Str }
counts = |found| {
	sized = |size| found.keep_if(|row| row.size == size).len().to_str()
	{ all: found.len().to_str(), small: sized("S"), medium: sized("M"), large: sized("L") }
}

headline : Str, List(Row) -> Try(Str, [Other])
headline = |line, found| match line.split_first(" plans: ") {
	Ok({ before, after }) if U64.from_str(before).is_ok() => match after.split_first(" large") {
		Ok({ after: rest, .. }) => {
			{ all, small, medium, large } = counts(found)
			Ok("${all} plans: ${small} small, ${medium} medium, ${large} large${rest}")
		}
		Err(_) => Err(Other)
	}
	_ => Err(Other)
}

milestone : Str, List(Row) -> Try(Str, [Other])
milestone = |line, found| match line.split_on("|") {
	["", title, _, _, _, _, ""] => match title.trim().split_first(". ") {
		Ok({ before: number, .. }) if U64.from_str(number).is_ok() => {
			{ all, small, medium, large } = counts(found.keep_if(|row| row.milestone == number))
			Ok("|${title}| ${all} | ${small} | ${medium} | ${large} |")
		}
		_ => Err(Other)
	}
	_ => Err(Other)
}

sample = "2 plans: 1 small, 0 medium, 1 large. In order.\n\n| Milestone | Plans | S | M | L |\n|---|---|---|---|---|\n| 1. Ground | 0 | 0 | 0 | 0 |\n| 2. Views | 2 | 1 | 0 | 1 |\n\n### 1. Ground\n\n| # | Plan | Area | Size | Unblocks |\n|---|---|---|---|---|\n\n### 2. Views\n\n| # | Plan | Area | Size | Unblocks |\n|---|---|---|---|---|\n| 4 | [Draw](ui/01-draw.md) | ui | S | 1 |\n| 5 | [Drag](ui/02-drag.md) | ui | L |  |\n\n## Later\n\n| [Not a plan](ui/03.md) | ui | S |"

sample_files = ["plans/README.md", "plans/ui/01-draw.md", "plans/ui/02-drag.md", "plans/spike/01-try.md"]

expect Plans.check({ text: sample, files: sample_files }) == []
expect Plans.check({ text: sample, files: sample_files.append("plans/ui/03.md") }) == ["plans/ui/03.md has no row in plans/README.md."]
expect Plans.check({ text: sample, files: sample_files.drop_if(|path| path == "plans/ui/02-drag.md") }) == ["plans/README.md has a row for plans/ui/02-drag.md, which does not exist."]
expect Plans.check({ text: sample.replace_first("| L |  |", "| XL |  |"), files: sample_files }) == ["The row for plans/ui/02-drag.md in plans/README.md needs the size S, M or L."]
expect Plans.check({ text: sample.replace_first("02-drag", "01-draw"), files: sample_files }).len() == 2
expect Plans.check({ text: sample.replace_first("| 5 |", "| 4 |"), files: sample_files }) == ["plans/README.md has more than one row with the number 4."]
expect Plans.check({ text: sample.replace_first("| 1. Ground |", "| Ground |"), files: sample_files }) == ["Milestone 1 has no line in the table of milestones in plans/README.md."]
expect Plans.check({ text: sample.replace_first("2 plans: ", "Plans: "), files: sample_files }).len() == 1

## A wrong total, in the headline or in the table, is found and written.
expect ["2 plans: 1 small", "| 2. Views | 2 | 1 |"].all(
	|right| {
		wrong = sample.replace_first(right, right.replace_first("1", "7"))
		wrong != sample and Plans.update(wrong) == sample and Plans.check({ text: wrong, files: sample_files }).len() == 1
	},
)
