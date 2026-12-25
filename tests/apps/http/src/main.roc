app [grants, main] { pf: platform "../../../../platform/main.roc" }

import pf.Engine exposing [Elem, File, Signal]
import pf.Format
import pf.Grants
import pf.Ui
import pf.Worker

# tag::http-grants[]
## Allow the default URL, the closed port used by its failure spec, the recording
## server that serves the Release Explorer fixture on loopback, and a device with plain HTTP,
## whose host `macos.json` lists too.
## A request to any other origin fails before opening a connection. Add another
## exact origin to this list when the app needs another server.
grants = Grants.use([Grants.http({ origins: ["https://example.com", "http://127.0.0.1:9", "http://127.0.0.1:8737", "http://printer.invalid"] }), Grants.files, Grants.workers])
expect Grants.check(grants) == Ok({})
# end::http-grants[]

## Fetch a URL to see transfer progress, then the response status, size
## and a preview. `watch_latest` cancels the previous transfer when Fetch
## starts another request. Cancel changes the request plan to an empty list.
main : Engine.Program(_)
# tag::http-env[]
main = Engine.program_store({ env_vars: ["HTTP_FETCH_URL"] }, start, |_boot| view()).with_workers([reader.registration()])

## A terminal or test can supply a starting URL. The HTTP grant still
## determines which origins the app may contact.
start : Engine.Boot -> Engine.Store(_, _)
start = |boot| store.with_initial(cells.url, Engine.boot_env(boot, "HTTP_FETCH_URL") ?? "https://example.com")

# end::http-env[]

## The request's serial distinguishes successive fetches of the same URL.
Fetch : { serial : U64, url : Str, timeout : Bool, active : Bool, body : [Nothing, Send(File)] }

## How the last request went, as the status badge shows it.
Outcome : [Idle, Fetching, Answered(U16), Failed(Str)]

store = Engine.store(
	HttpFetch,
	{
		url: Engine.cell(""),
		timeout: Engine.cell(Bool.False),
		request: Engine.cell({ serial: 0, url: "", timeout: Bool.False, active: Bool.False, body: Nothing }),
		outcome: Engine.cell(Idle),
		status: Engine.cell("Enter a URL and press Fetch."),
		body: Engine.cell(Read),
		preview: Engine.cell(""),
	}.Engine.Cells,
)

# TODO(open-top-level)
cells : {
	url : Engine.Cell(_, Str),
	timeout : Engine.Cell(_, Bool),
	request : Engine.Cell(_, Fetch),
	outcome : Engine.Cell(_, Outcome),
	status : Engine.Cell(_, Str),
	body : Engine.Cell(_, [Read, Unread(File)]),
	preview : Engine.Cell(_, Str),
}
cells = store.cells()

view : () -> Elem(Engine.StoreRoot(_))
view = || {
	request = cells.request.signal()
	outcome = cells.outcome.signal()
	Ui.vstack(
		{ spacing: 14, align: Fill, padding: All(6), width: AtLeast(520) },
		[
			Ui.text("HTTP fetch", { style: Title2, weight: Semibold }),
			Ui.box(
				{ fill: ControlBackground, radius: 12, padding: All(12), width: Fill },
				Ui.vstack(
					{ spacing: 8, align: Fill },
					[
						Ui.form(
							{ on_submit: Engine.handle_by(starting(), |next, _| started(next)), align: Fill },
							[
								Ui.hstack(
									{},
									[
										Ui.image("globe", { color: SecondaryLabel }),
										Ui.text_field(cells.url.signal(), { label: "Request URL", placeholder: "https://…", on_input: Engine.handle(|typed| [cells.url.set(typed)]), bezel: Rounded, width: Fill }),
										Ui.submit_button("Fetch", { icon: Symbol("arrow.down.circle") }),
										Ui.button("Cancel", { on_press: Engine.handle_by(request, |r, _| cancelled(r)), enabled: request.map(|r| r.active) }),
									],
								),
							],
						),
						Ui.hstack(
							{},
							[
								Ui.checkbox("Time out after 2 s", { checked: cells.timeout.signal(), on_change: Engine.handle(|on| [cells.timeout.set(on)]) }),
								Ui.file_button("Send File…", { on_files: Engine.handle_by(starting(), sending) }),
							],
						),
					],
				),
			),
			Ui.text("Response", { style: Headline }),
			Ui.hstack(
				{ spacing: 10 },
				[
					## The badge's colour follows the outcome: a `box_s`.
					Ui.box_s(outcome.map(badge_look), Ui.text(outcome.map(badge_text), { style: Caption1, weight: Bold, color: Adaptive({ light: 0xffffff, dark: 0xffffff }) })),
					Ui.progress_spinner(request.map(|r| if (r.active) Indeterminate else Idle), { label: "Request", size: Small }),
					Ui.text(cells.status.signal(), { color: SecondaryLabel, overflow: TruncateMiddle, squeeze: Yield }),
				],
			),
			Ui.box(
				{ fill: TextBackground, border: Line({ color: Separator, width: 1 }), padding: All(14), radius: 12, width: Fill },
				Ui.text_s(
					cells.preview.signal().map(|p| if (p.is_empty()) "The start of the body appears here." else p),
					cells.preview.signal().map(|p| { style: Callout, design: Monospaced, overflow: WrapUpTo(8), width: Fill, color: if (p.is_empty()) TertiaryLabel else Label }),
				),
			),
			# tag::http-watch[]
			Engine.watch_latest(request, plan, Engine.react(answered).with_progress({ every_ms: 100 }, Engine.react_progress(receiving))),
			# end::http-watch[]
			Engine.watch_latest(
				cells.body.signal(),
				|body| match body {
					Unread(file) => [reader.ask(file)]
					Read => []
				},
				# The file goes when no cell has it.
				Engine.react(|_, text| [cells.body.set(Read), cells.preview.set(text ?? "The body can't be read.")]),
			),
		],
	)
}

## A badge's words: the status code, or what happened instead.
badge_text : Outcome -> Str
badge_text = |outcome|
	match outcome {
		Idle => "IDLE"
		Fetching => "…"
		Answered(code) => code.to_str()
		Failed(why) => why
	}

## Green for 2xx, red for 4xx and 5xx, orange for a failure before any
## answer, grey otherwise.
badge_look : Outcome -> Ui.BoxProps
badge_look = |outcome| {
	fill : Ui.BoxFill
	fill = match outcome {
		Answered(code) if code >= 200 and code < 300 => Green
		Answered(code) if code >= 400 => Red
		Failed(_) => Orange
		_ => Gray
	}
	{ fill, radius: 5, padding: Axes({ horizontal: 7, vertical: 2 }) }
}

## The next request, read when Fetch is pressed.
starting : () -> Signal(ctx, Fetch)
	where [ctx.store : () -> Engine.Reach(ctx, _)]
starting = ||
	{ url: cells.url.signal(), timeout: cells.timeout.signal(), last: cells.request.signal() }.Signal.map(|{ url, timeout, last }| { serial: last.serial + 1, url: url.trim(), timeout, active: Bool.True, body: Nothing })

started : Fetch -> List(Engine.Write(_))
started = |next| [cells.request.set(next), cells.outcome.set(Fetching), cells.status.set("Fetching ${next.url} (#${next.serial.to_str()})…"), cells.body.set(Read), cells.preview.set("")]

cancelled : Fetch -> List(Engine.Write(_))
cancelled = |r| [cells.request.set({ ..r, active: Bool.False, body: Nothing }), cells.outcome.set(Idle), cells.status.set("Cancelled #${r.serial.to_str()}")]

# tag::http-upload[]
## The file button hands over the chosen file, and the next request has it. The
## button takes one file at a time, so there is one or none.
sending : Fetch, Engine.Received -> List(Engine.Write(_))
sending = |next, { files, .. }| match files {
	[file, ..] => started({ ..next, body: Send(file) })
	[] => []
}

## A chosen file is the body of the request. Without one the request only asks.
plan : Fetch -> List(Engine.Ask(Engine.Response, Engine.HttpFailure))
plan = |r| {
	timeout = if (r.timeout) Ms(2000) else Unlimited
	match r.body {
		_ if !r.active => []
		Nothing => [Engine.http({ url: r.url, timeout, cache: NoStore })]
		Send(file) => [Engine.upload(file, { url: r.url, method: "PUT", timeout })]
	}
}

# end::http-upload[]

## The answer for the request it was issued for; a superseded or cancelled
## request never gets here.
answered : Fetch, Try(Engine.Response, Engine.HttpFailure) -> List(Engine.Write(_))
answered = |r, result| {
	done = |outcome, text| [cells.request.set({ ..r, active: Bool.False, body: Nothing }), cells.outcome.set(outcome), cells.status.set("#${r.serial.to_str()}: ${text}")]
	match result {
		Ok(response) => done(Answered(response.status), "${Format.bytes(response.body.size(), Format.en_us)} from ${r.url}").concat([cells.body.set(Unread(response.body))])
		Err(Timeout) => done(Failed("TIMEOUT"), "no answer within 2 s")
		Err(NotGranted) => done(Failed("NOT GRANTED"), "Grants.http does not list this server")
		Err(FileUnreadable) => done(Failed("NO FILE"), "the file has changed, so choose it again")
		Err(why) => done(Failed("FAILED"), Str.inspect(why))
	}
}

receiving : Fetch, Engine.Transfer -> List(Engine.Write(_))
receiving = |r, transfer| {
	of = match transfer.total {
		Known(total) => " of ${Format.bytes(total, Format.en_us)}"
		Unknown => ""
	}
	[cells.status.set("Fetching #${r.serial.to_str()}: ${Format.bytes(transfer.done, Format.en_us)}${of}")]
}

## A body can be long, so only a worker reads it, and only its start.
reader : Worker.Task(File, Str, [Unreadable, OutsideFile])
reader = Worker.task({ name: "http/read", run!: |body| Ok(preview(body.read!({ start: 0, len: body.size().min(400) })?)) })

## Flatten the start of a response onto one line.
preview : List(U8) -> Str
preview = |start_of_body| Str.join_with(Str.from_utf8_lossy(start_of_body).split_on("\n").map(|line| line.trim()), " ")

## Trim and join the lines of a response preview.
expect preview("a\n  b".to_utf8()) == "a b"

## A cancelled request plan asks for no effects.
expect plan({ serial: 1, url: "u", timeout: Bool.False, active: Bool.False, body: Nothing }).is_empty()

## The badge distinguishes HTTP status from a transfer failure.
expect [badge_text(Answered(404)), badge_text(Failed("TIMEOUT"))] == ["404", "TIMEOUT"]
