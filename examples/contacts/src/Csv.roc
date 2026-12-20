## Encode export rows with the maintained CSV package. See build_csv! in
## src/main.roc for column selection and the worker's file builder.
# tag::table-csv[]
import parser.CSV

## Encode the address book as a CSV file that is safe to open in a spreadsheet.
Csv := [].{

	## Protect spreadsheet readers before the CSV writer handles quoting.
	safe_cell : Str -> Str
	safe_cell = |text|
		if ["=", "+", "-", "@", "\t", "\r"].any(|prefix| text.starts_with(prefix)) {
			"'${text}"
		} else {
			text
		}

	## Encode rows of text, including the header, to bytes ready for a file.
	encode : List(List(Str)) -> Try(List(U8), [CannotEncode])
	encode = |rows| {
		records = rows.map(|row| row.map(|cell| Csv.safe_cell(cell).to_utf8()))
		CSV.encode(CSV.{ records }, {}).map_err(|_| CannotEncode)
	}
}
# end::table-csv[]

## Treat every untrusted column as text, including a formula-like file name.
expect ["=2+2", "+1", "-1", "@a", "\tfile", "\rfile"].all(|text| Csv.safe_cell(text) == "'${text}") and Csv.safe_cell("") == "" and Csv.safe_cell("a=b") == "a=b"

## Let the CSV writer escape commas, quotes and embedded newlines.
expect {
	rows = [["File", "Status"], ["=a,\"b\"", "two\nlines"]]
	Csv.encode(rows) == Ok("File,Status\r\n\"'=a,\"\"b\"\"\",\"two\nlines\"\r\n".to_utf8())
}
