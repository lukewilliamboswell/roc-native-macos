import engine.EngineHost
import Engine
import ServiceWire

## Print a document through the print panel of macOS, where the person chooses the
## printer, the pages and the paper, or saves a PDF. The app lists `Grants.print`.
##
## A document is described for paper and not taken from a window, because a window has
## only the rows that are in sight. It prints black on white, with the title, the date
## and the number of each page. A PDF has no accessibility tags.
Print := [].{

	## What a document is made of, from top to bottom. `Text` breaks its lines at the
	## width of the page and goes on to the next one. A line break in it is kept.
	## `rows` makes a `Table`. `PageBreak` begins a new page.
	Block := [Heading(Str), Text(Str), Table(Print.Table), PageBreak]

	## The rows of a table, which `rows` makes.
	Table :: { write : List(U8), U64 -> List(U8) }

	## A column of a table: its heading, how it reads its cell from a row, its share
	## of the width next to the shares of the others, where 0 counts as 1, and where its
	## texts stand.
	Column(row) := {
		heading : Str,
		cell : row -> Str,
		share : U32 ?? 1,
		align : [Leading, Trailing] ?? Leading,
	}

	## Rows of a table, which prints nothing without a column. A cell breaks its lines at the width of its column. A row stays
	## on one page, unless it is taller than a page. The headings stand at the top of
	## each page, and also when there are no rows. `rows` right after `rows` with equal
	## headings, shares and alignments goes on with the same table.
	rows : List(Print.Column(row)), List(row) -> Print.Block
	rows = |columns, list| Table(Print.Table.({ write: |bytes, most| write_rows(bytes, most, columns, list) }))

	## A document, which never changes.
	Document :: [Short(List(U8)), TooLong].{
		is_eq : _
	}

	## A short document, such as a card or a letter. `show` answers `TooLarge` for one
	## with more than about 256 KiB of text, which is about 100 pages.
	of : List(Print.Block) -> Print.Document
	of = |blocks| {
		var $bytes = []
		for block in blocks {
			$bytes = write_block($bytes, max_short, block)
			if $bytes.len() > max_short {
				return Print.Document.TooLong
			}
		}
		Print.Document.Short($bytes)
	}

	## What `show` prints with. `title` stands at the top of each page and names the
	## job, and so a PDF that the person saves. A line break in it becomes a space, and
	## it ends after 200 characters. An empty one is the name of the app.
	ShowProps := { title : Str, orientation : [Portrait, Landscape] ?? Portrait }

	## How the person answered. `Printed`: macOS has all the pages, for a printer or a
	## PDF. It does not mean that the paper has come out.
	Answer : [Printed, Canceled]

	## Why nothing was printed. `NotPrinted`: macOS could not print it, or could not
	## write the PDF. `Unavailable`: the app has no window for the panel.
	## `NotGranted`: the app's grants do not list `Grants.print`. `Refused`: the page
	## has too many requests in flight. One that `Engine.on_post` sends waits instead.
	ShowError : [NotGranted, TooLarge, NotPrinted, Unavailable, Refused]

	## Show the print panel, on the window whose input asked and after the panels that
	## were asked for before it.
	##
	## Only the person can close the panel. If what asked is gone by then, Print still
	## prints and nobody gets the answer. So ask from a sender of the store
	## (`Engine.on_post`), which stays. A window that the app removes waits for its panel.
	show : Print.Document, Print.ShowProps -> Engine.Ask(Print.Answer, Print.ShowError)
	show = |document, Print.ShowProps.({ title, orientation })| match document {
		TooLong => EngineHost.service_ask(request([], Refused([])), |_| Err(TooLarge))
		Short(bytes) => {
			way = match orientation {
				Portrait => 0
				Landscape => 1
			}
			EngineHost.service_ask(request(ServiceWire.put_str([way], title).concat(bytes), None), outcome)
		}
	}
}

max_short : U64
max_short = 262_144

print_kind : U16
print_kind = 216

request = |payload, local_refusal| {
	kind: print_kind,
	payload,
	handles: [],
	policy: { dispose: Cancel, supersede: Cancel, keep_current: Allow, delivery: OneShot, exclusive: 0 },
	local_refusal,
}

outcome : EngineHost.ServiceOutcome -> Try(Print.Answer, Print.ShowError)
outcome = |answer| match answer {
	Refused => Err(Refused)
	Answered({ tag: 248, payload: [1], handles: [] }) => Ok(Printed)
	Answered({ tag: 248, payload: [2], handles: [] }) => Ok(Canceled)
	Answered({ tag: 249, payload: [1], handles: [] }) => Err(Unavailable)
	Answered({ tag: 249, payload: [2], handles: [] }) => Err(NotPrinted)
	Answered({ tag: 253, payload: [], handles: [] }) => Err(NotGranted)
	_ => crash "contract: wrong outcome for a print"
}

## Append a block. Rows stop soon after `most` bytes, which the caller checks.
write_block : List(U8), U64, Print.Block -> List(U8)
write_block = |bytes, most, block| match block {
	Heading(text) => ServiceWire.put_str(bytes.append(1), text)
	Text(text) => ServiceWire.put_str(bytes.append(2), text)
	Table(Print.Table.({ write })) => write(bytes, most)
	PageBreak => bytes.append(4)
}

write_rows : List(U8), U64, List(Print.Column(row)), List(row) -> List(U8)
write_rows = |bytes, most, columns, list| {
	if columns.is_empty() {
		return bytes
	}
	var $bytes = ServiceWire.put_u32(bytes.append(3), columns.len().to_u32_wrap())
	for Print.Column.({ heading, share, align, .. }) in columns {
		side = match align {
			Leading => 0
			Trailing => 1
		}
		$bytes = ServiceWire.put_str(ServiceWire.put_u32($bytes, share).append(side), heading)
	}
	$bytes = ServiceWire.put_u32($bytes, list.len().to_u32_wrap())
	for row in list {
		if $bytes.len() > most {
			return $bytes
		}
		for Print.Column.({ cell, .. }) in columns {
			$bytes = ServiceWire.put_str($bytes, cell(row))
		}
	}
	$bytes
}

number_column : Print.Column(U64)
number_column = { heading: "N", cell: |n| n.to_str(), align: Trailing }

expect Print.of([Heading("Hi"), PageBreak]) == Short([1, 2, 0, 0, 0, 'H', 'i', 4])

## A table says its columns, how many rows it has and the text of each cell.
expect Print.of([Print.rows([number_column], [7, 10])]) == Short([3, 1, 0, 0, 0, 1, 0, 0, 0, 1, 1, 0, 0, 0, 'N', 2, 0, 0, 0, 1, 0, 0, 0, '7', 2, 0, 0, 0, '1', '0'])

expect Print.of([Text(Str.repeat("a", max_short))]) == TooLong
expect Print.of([Print.rows([number_column], List.repeat(1, max_short))]) == TooLong
expect Print.of([]) == Short([])
