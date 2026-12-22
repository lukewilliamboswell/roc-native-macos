app [grants, main] { pf: platform "../../../../platform/main.roc" }

import pf.Engine exposing [Elem, Signal]
import pf.Grants
import pf.Ui

# tag::http-grants[]
## Allow the default URL, the closed port used by its failure spec, and the
## recording server that serves the Releases fixture on loopback.
## A request to any other origin fails before opening a connection. Add another
## exact origin to this list when the app needs another server.
grants = Grants.use([Grants.http({ origins: ["https://example.com", "http://127.0.0.1:9", "http://127.0.0.1:8737"] })])
expect Grants.check(grants) == Ok({})
# end::http-grants[]

## Fetch a URL to see transfer progress, then the response status, size
## and a preview. `watch_latest` cancels the previous transfer when Fetch
## starts another request. Cancel changes the request plan to an empty list.
main : Engine.Program(_)
# tag::http-env[]
main = Engine.program_store({ env_vars: ["HTTP_FETCH_URL"] }, start, |_boot| view())

## A terminal or test can supply a starting URL. The HTTP grant still
## determines which origins the app may contact.
start : Engine.Boot -> Engine.Store(_, _)
start = |boot| store.with_initial(cells.url, Engine.boot_env(boot, "HTTP_FETCH_URL") ?? "https://example.com")

# end::http-env[]

## The request's serial distinguishes successive fetches of the same URL.
Fetch : { serial : U64, url : Str, timeout : Bool, active : Bool }

## How the last request went, as the status badge shows it.
Outcome : [Idle, Fetching, Answered(U16), Failed(Str)]

store = Engine.store(
	HttpFetch,
	{
		url: Engine.cell(""),
		timeout: Engine.cell(Bool.False),
		request: Engine.cell({ serial: 0, url: "", timeout: Bool.False, active: Bool.False }),
		outcome: Engine.cell(Idle),
		status: Engine.cell("Enter a URL and press Fetch."),
		preview: Engine.cell(""),
	}.Engine.Cells,
)

# TODO: Remove this annotation with the first Roc release after 0.1.0. See
# "A top-level value with an open type" in UPSTREAM_COMPILER_BUGS.md.
cells : {
	url : Engine.Cell(_, Str),
	timeout : Engine.Cell(_, Bool),
	request : Engine.Cell(_, Fetch),
	outcome : Engine.Cell(_, Outcome),
	status : Engine.Cell(_, Str),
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
						Ui.checkbox("Time out after 2 s", { checked: cells.timeout.signal(), on_change: Engine.handle(|on| [cells.timeout.set(on)]) }),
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
	fill : Ui.Color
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
	{ url: cells.url.signal(), timeout: cells.timeout.signal(), last: cells.request.signal() }.Signal.map(|{ url, timeout, last }| { serial: last.serial + 1, url: url.trim(), timeout, active: Bool.True })

started : Fetch -> List(Engine.Write(_))
started = |next| [cells.request.set(next), cells.outcome.set(Fetching), cells.status.set("Fetching ${next.url} (#${next.serial.to_str()})…"), cells.preview.set("")]

cancelled : Fetch -> List(Engine.Write(_))
cancelled = |r| [cells.request.set({ ..r, active: Bool.False }), cells.outcome.set(Idle), cells.status.set("Cancelled #${r.serial.to_str()}")]

plan : Fetch -> List(Engine.Ask(Engine.Response, Engine.HttpFailure))
plan = |r|
	if (r.active)
		[Engine.http({ url: r.url, timeout: if (r.timeout) Ms(2000) else Unlimited, cache: NoStore })]
	else
		[]

## The answer for the request it was issued for; a superseded or cancelled
## request never gets here.
answered : Fetch, Try(Engine.Response, Engine.HttpFailure) -> List(Engine.Write(_))
answered = |r, result| {
	done = |outcome, text| [cells.request.set({ ..r, active: Bool.False }), cells.outcome.set(outcome), cells.status.set("#${r.serial.to_str()}: ${text}")]
	match result {
		Ok(response) => done(Answered(response.status), "${size(response.body.count_utf8_bytes())} from ${r.url}").concat([cells.preview.set(preview(response.body))])
		Err(Network(message)) => done(Failed("NETWORK"), message)
		Err(Timeout) => done(Failed("TIMEOUT"), "no answer within 2 s")
		Err(Refused) => done(Failed("REFUSED"), "too many requests in flight")
	}
}

receiving : Fetch, Engine.Transfer -> List(Engine.Write(_))
receiving = |r, transfer| {
	of = match transfer.total {
		Known(total) => " of ${size(total)}"
		Unknown => ""
	}
	[cells.status.set("Fetching #${r.serial.to_str()}: ${size(transfer.done)}${of}")]
}

## A byte count for people: bytes, KB or MB (1000s, as the Finder counts).
size : U64 -> Str
size = |bytes|
	if bytes < 1000 {
		"${bytes.to_str()} bytes"
	} else if bytes < 1_000_000 {
		"${(bytes // 1000).to_str()}.${((bytes % 1000) // 100).to_str()} KB"
	} else {
		"${(bytes // 1_000_000).to_str()}.${((bytes % 1_000_000) // 100_000).to_str()} MB"
	}

## Flatten up to 400 bytes of the decoded response text onto one line.
preview : Str -> Str
preview = |body| Str.join_with(Str.from_utf8_lossy(body.to_utf8().take_first(400)).split_on("\n").map(|line| line.trim()), " ")

## Trim and join the lines of a response preview.
expect preview("a\n  b") == "a b"

## A cancelled request plan asks for no effects.
expect plan({ serial: 1, url: "u", timeout: Bool.False, active: Bool.False }).is_empty()

## Report response sizes in decimal units.
expect [size(512), size(1_256), size(3_400_000)] == ["512 bytes", "1.2 KB", "3.4 MB"]

## The badge distinguishes HTTP status from a transfer failure.
expect [badge_text(Answered(404)), badge_text(Failed("NETWORK"))] == ["404", "NETWORK"]
