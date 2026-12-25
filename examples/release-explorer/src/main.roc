## Browse the releases for one public repository. Change Repo.to_url to
## call another API and Release.decode to describe that API's response.
## The default build talks to GitHub. The recording build can only reach
## the local fixture server and never accepts an access token.
app [grants, main] {
	logic: "../logic/main.roc",
	pf: platform "../../../platform/main.roc",
	time: "https://github.com/lukewilliamboswell/roc-time/releases/download/0.6.1/roc-time-BXJSgpnY5WHHL3ww6LnqE4M8K3uYU8p9G5bvvn2pdQAb.tar.zst",
}

import logic.Outcome
import logic.Repo
import logic.Release
import pf.Engine exposing [Elem, File, Signal]
import pf.Format
import pf.Files
import pf.Grants
import pf.Ui
import pf.Worker
import pf.Workspace
import time.FixedOffset
import time.GregorianDate
import time.OffsetTimestamp
import "../config/selected/api-origin.txt" as origin : Str

## Select the API before compiling. Demo recordings use a loopback-only build.
api_origin = origin.trim()

github = "https://api.github.com"

uses_github : Str -> Bool
uses_github = |base| base == github

# tag::release-grants[]
## The address of a release comes from the server, so the browser gets only `https`.
## `sandbox` in `macos.json` lists `http` too, and `roc run macos test` compares the two.
grants = Grants.use([Grants.http({ origins: [api_origin] }), Grants.workers, Grants.open_urls({ schemes: ["https"] })])

# end::release-grants[]

## The app needs only the configured API origin and a decoder worker.
expect Grants.check(grants) == Ok({}) and (uses_github(api_origin) or api_origin == "http://127.0.0.1:8737")

## A single watch owns the request, decoding job and optional clock sample.
## Each new submission changes the serial even for two identical loads.
Job : [Idle, Fetch({ serial : U64, project : Repo, token : Str }), Decode({ project : Repo, body : File }), Reset({ headers : Outcome.Headers, signed_in : Bool })]

Reply : [Received(Engine.Response), Decoded({ items : List(Release), page : File }), Clock(I64)]

Entry : { name : Str, token : Str, serial : U64 }

main : Engine.Program(_)
main = browser(api_origin)

browser : Str -> Engine.Program(_)
browser = |base| Engine.program_store(
	# A release can be older than the year of time-zone changes that an app gets by default.
	{ storage_keys: ["recent"], zone_days: 7305, env_vars: if (base == github) ["RELEASE_EXPLORER_GITHUB_TOKEN"] else [] },
	|boot| start(boot).sending([browsing]),
	|boot| view(base, { zone: boot.zone, region: boot.region }, Engine.boot_storage(boot, "recent").is_ok()),
).with_workers([decoder.registration(), opener.registration()])

store = Engine.store(
	ReleaseExplorer,
	{
		name: Engine.cell("roc-lang/roc"),
		token: Engine.cell(""),
		recent: Engine.cell([]),
		serial: Engine.cell(0.U64),
		job: Engine.cell(Idle),
		progress: Engine.cell(Indeterminate),
		items: Engine.cell([]),
		selected: Engine.cell(0.U64),
		message: Engine.cell("Enter an owner and repository, then press Return."),
		retry: Engine.cell(Bool.False),
		latest: Engine.cell(NoPage),
		untouched: Engine.cell(Bool.True),
		pages: Engine.outbox_cell({}),
		unopened: Engine.cell(""),
	}.Engine.Cells,
)

# TODO(open-top-level)
## Handlers and views share these cells.
## Give every cell its type here. An empty list, outbox or tag leaves the
## type open, and Roc then builds the whole store again at each reference
## to `cells` instead of once at compile time.
cells : {
	name : Engine.Cell(_, Str),
	token : Engine.Cell(_, Str),
	recent : Engine.Cell(_, List(Str)),
	serial : Engine.Cell(_, U64),
	job : Engine.Cell(_, Job),
	progress : Engine.Cell(_, Ui.Progress),
	items : Engine.Cell(_, List(Release)),
	selected : Engine.Cell(_, U64),
	message : Engine.Cell(_, Str),
	retry : Engine.Cell(_, Bool),
	latest : Engine.Cell(_, [NoPage, Page(File)]),
	untouched : Engine.Cell(_, Bool),
	pages : Engine.OutboxCell(_, Str),
	unopened : Engine.Cell(_, Str),
}
cells = store.cells()

# tag::view-on-github[]
## Open the page of a release in the person's browser. The browser comes forward, so
## only a failure needs a message.
browsing : Engine.StoreSender(_)
browsing = cells.pages.sent_by(
	Engine.on_post(
		|page| [Workspace.open_url(page)],
		Engine.react(
			|_, answer| match answer {
				Ok({}) => []
				Err(_) => [cells.unopened.set("Not opened. Look for it on github.com.")]
			},
		),
	),
)

view_on_github : Signal(Engine.StoreRoot(_), Release) -> Elem(Engine.StoreRoot(_))
view_on_github = |release| Ui.button(
	"View on GitHub",
	{
		on_press: Engine.handle_by(release, |r, _| [cells.unopened.set(""), cells.pages.post(r.page)]),
		enabled: release.map(|r| !r.page.is_empty()),
		size: Small,
		icon: Symbol("arrow.up.right.square"),
	},
)

# end::view-on-github[]

## Only validated repository names go into storage. A token stays in
## memory for this run and is sent only to the GitHub API.
start : Engine.Boot -> Engine.Store(_, _)
start = |boot| {
	history = Repo.restore(Engine.boot_storage(boot, "recent") ?? "")
	token = Engine.boot_env(boot, "RELEASE_EXPLORER_GITHUB_TOKEN") ?? ""
	store.with_initial(cells.recent, history).with_initial(cells.token, token)
}

## Validate the untrimmed field. A typo clears any earlier result and
## cancels the job so an old response cannot cover the explanation.
load : Entry -> List(Engine.Write(_))
load = |entry| {
	clear = [cells.untouched.set(Bool.False), cells.items.set([]), cells.unopened.set(""), cells.retry.set(Bool.False), cells.progress.set(Indeterminate)]
	match Repo.parse(entry.name) {
		Err(_) => clear.concat([cells.job.set(Idle), cells.message.set("Enter a repository as owner/name, for example roc-lang/roc.")])
		Ok(project) => {
			serial = entry.serial + 1
			token = entry.token.trim()
			if !token.to_utf8().all(|b| b >= 33 and b <= 126) {
				return clear.concat([cells.job.set(Idle), cells.message.set("Remove spaces and line breaks from the token, or leave it blank.")])
			}
			clear.concat([
				cells.serial.set(serial),
				cells.job.set(Fetch({ serial, project, token })),
				cells.message.set("Loading ${project.to_str()}…"),
			])
		}
	}
}

# tag::release-request[]
## Construct one GET from a validated repository. No user-entered URL
## can change the origin. The fixture variant serves one captured page.
request : Str, Repo, Str -> Engine.Ask(Engine.Response, Engine.HttpFailure)
request = |base, project, token| {
	url = if (base == github) project.to_url() else "${base}/roc-releases.json"
	Engine.http({ url, headers: request_headers(base, token), timeout: Ms(10000), cache: NoStore })
}

## Send the optional token only to the GitHub API.
request_headers : Str, Str -> Outcome.Headers
request_headers = |base, token| {
	accept = [("Accept", "application/vnd.github+json")]
	if (base == github and !token.is_empty()) accept.append(("Authorization", "Bearer ${token}")) else accept
}

# end::release-request[]

expect {
	accept = [("Accept", "application/vnd.github+json")]
	request_headers(github, "demo-only") == accept.append(("Authorization", "Bearer demo-only"))
		and request_headers(github, "") == accept
		and request_headers("http://127.0.0.1:8737", "demo-only") == accept
}

# tag::release-worker[]
## A response can be several megabytes, so its body is a file. Only this worker reads
## it, and it returns only the typed fields the window displays.
decoder : Worker.Task({ project : Str, body : File }, { items : List(Release), page : File }, [Unreadable, TooLarge, NotJson, NotReleases])
decoder = Worker.task({
	name: "release-explorer/decode",
	run!: |{ project, body }| {
		text = body.contents_utf8!({ max_bytes: body.size() }) ? |why| if (why == InvalidUtf8) NotJson else Unreadable
		items = Release.decode(text)?
		# One file holds the project and its page, so they always match.
		out = Files.build!({ name: "latest" })
		out.append!("${project}\n".to_utf8())?
		out.append_file!(body)
		Ok({ items, page: out.finish!() })
	},
})

# end::release-worker[]

## The page that loaded last, for the next launch. A launch without one, or
## with one that does not read, starts empty as the first launch did.
opener : Worker.Task({}, { project : Str, items : List(Release) }, [NoPage])
opener = Worker.task({
	name: "release-explorer/open-latest",
	run!: |{}| {
		file = Files.stored!(latest_key) ? |_| NoPage
		# A response has at most 16 MiB, and the project's name comes first.
		text = file.contents_utf8!({ max_bytes: 17_825_792 }) ? |_| NoPage
		{ before: project, after: body } = text.split_first("\n") ? |_| NoPage
		Ok({ project, items: Release.decode(body) ? |_| NoPage })
	},
})

latest_key = "latest"

## Show the stored page unless someone typed or pressed Load before it came.
opened : Bool, Try({ project : Str, items : List(Release) }, _) -> List(Engine.Write(_))
opened = |untouched, answer| match answer {
	Ok({ project, items: [first, .. as rest] }) if untouched => [
		cells.name.set(project),
		cells.items.set([first].concat(rest)),
		cells.selected.set(first.id),
		cells.message.set("${project}  ·  ${count(rest.len() + 1, "release")} when last loaded"),
	]
	_ => []
}

# tag::release-plan[]
## Each phase asks for at most one effect. A fresh clock sample avoids
## using the app's launch time to calculate when a rate limit resets.
plan : Str, Job -> List(Engine.Ask(Reply, Outcome.Result))
plan = |base, job| match job {
	Idle => []
	Fetch({ project, token, .. }) => [request(base, project, token).map_ok(|response| Received(response)).map_err(transport)]
	Decode({ project, body }) => [decoder.ask({ project: project.to_str(), body }).map_ok(|page| Decoded(page)).map_err(decode_failure)]
	Reset(_) => [Engine.environment({}).map_ok(|fresh| Clock(fresh.now_ms)).map_err(|_| Interrupted)]
}

transport : Engine.HttpFailure -> Outcome.Result
transport = |failure| match failure {
	Timeout => Timeout
	Offline | NameNotFound | Unreachable | ConnectionLost => Network
	Tls(_) => Insecure
	Refused => Refused
	TooLarge => TooLarge
	DiskFull => DiskFull
	# The reader can do nothing about these but try again.
	NotGranted | InvalidUrl | RefusedHeader(_) | TooManyRedirects | TooManyHandles | FileUnreadable | Unavailable(_) => Failed
}

decode_failure : Worker.Error([Unreadable, TooLarge, NotJson, NotReleases]) -> Outcome.Result
decode_failure = |failure| match failure {
	Failed(NotJson) => NotJson
	Failed(NotReleases) => NotReleases
	_ => Interrupted
}

# end::release-plan[]

## A rate-limit header has meaning only on a refused request. Every
## other non-success status can be explained without reading the body.
answered : Job, Try(Reply, Outcome.Result) -> List(Engine.Write(_))
answered = |job, result| match (job, result) {
	(Fetch({ project, token, .. }), Ok(Received(response))) => {
		if response.status >= 200 and response.status < 300 {
			[cells.job.set(Decode({ project, body: response.body })), cells.message.set("Reading the release notes…")]
		} else if Outcome.limited(response.status, response.headers) {
			[cells.job.set(Reset({ headers: response.headers, signed_in: !token.is_empty() }))]
		} else {
			problem(Http({ status: response.status, project: project.to_str(), headers: response.headers }))
		}
	}
	(Decode({ project, .. }), Ok(Decoded({ items, page }))) => {
		remember = cells.recent.update(|names| Repo.remember(names, project))
		match items.first() {
			Err(_) => problem(Empty).append(remember)
			Ok(first) => [remember, cells.latest.set(Page(page)), cells.items.set(items), cells.selected.set(first.id), cells.job.set(Idle), cells.message.set("${project.to_str()}  ·  ${count(items.len(), "release")}")]
		}
	}
	(Reset(info), answer) => {
		now = match answer {
			Ok(Clock(ms)) if ms >= 0 => ms.to_u64_wrap() // 1000
			_ => 18446744073709551615
		}
		ended(Outcome.sentence({ status_or_error: Limit(info), now_epoch_s: now }))
	}
	(_, Err(failure)) => problem(failure)
	_ => problem(Interrupted)
}

problem : Outcome.Result -> List(Engine.Write(_))
problem = |why| ended(Outcome.sentence({ status_or_error: why, now_epoch_s: 0 }))

ended : Str -> List(Engine.Write(_))
ended = |message| [cells.job.set(Idle), cells.message.set(message), cells.retry.set(Bool.True)]

count : U64, Str -> Str
count = |n, noun| if (n == 1) "1 ${noun}" else "${n.to_str()} ${noun}s"

## The byte count belongs to the current GET. A transfer with no
## Content-Length stays indeterminate until the response arrives.
receiving : Job, Engine.Transfer -> List(Engine.Write(_))
receiving = |job, sample| match (job, sample.direction) {
	(Fetch(_), Receiving) => [cells.progress.set(Outcome.download(sample.done, sample.total))]
	_ => []
}

## No load is sent until the user asks for one.
expect plan(github, Idle).is_empty()

## The user sees a sentence for transport and worker failures alike.
expect transport(Timeout) == Timeout and transport(NameNotFound) == Network and transport(Tls(Expired)) == Insecure and transport(TooManyRedirects) == Failed and decode_failure(Failed(NotJson)) == NotJson and decode_failure(Refused) == Interrupted

## Where the user is, which decides on what day a release came out and how to write it.
Place : { zone : Engine.Zone, region : Format.Region }

## Submit starts or replaces a load. The combo box combines free input
## with a dropdown of the last twenty projects that returned a release list.
view : Str, Place, Bool -> Elem(Engine.StoreRoot(_))
view = |base, place, loaded_before| {
	entry = { name: cells.name.signal(), serial: cells.serial.signal(), token: cells.token.signal() }.Signal.map(|v| v)
	items = cells.items.signal()
	selection = cells.selected.signal()
	picked = items.map2(selection, |rows, id| rows.find_first(|item| item.id == id))
	idle = cells.job.signal().map(|job| job == Idle)
	message = cells.message.signal()
	message_style = { style: Callout, color: SecondaryLabel, width: Fill, overflow: Wrap }
	Ui.vstack(
		{ spacing: 12, padding: All(16), align: Fill, width: AtLeast(730) },
		[
			Ui.hstack(
				{ align: Center, spacing: 8 },
				[
					Ui.image("shippingbox.fill", { style: Title1, color: Accent }),
					Ui.text("Release Explorer", { style: Title1, weight: Semibold }),
					Ui.spacer(),
					Ui.progress_spinner(
						cells.job.signal().map2(
							cells.progress.signal(),
							|job, progress| match job {
								Idle => Idle
								Fetch(_) => progress
								_ => Indeterminate
							},
						),
						{ label: "Loading releases", size: Small },
					),
					Ui.text("GitHub", { style: Headline, color: SecondaryLabel }),
				],
			),
			Ui.form(
				{ on_submit: Engine.handle_by(entry, |value, _| load(value)), align: Fill, spacing: 6 },
				[
					Ui.hstack(
						{ align: Center, spacing: 8 },
						[
							Ui.text("Repository", { weight: Medium }),
							Ui.combo_box(
								cells.name.signal(),
								{
									label: "Repository",
									placeholder: "owner/name",
									width: Fill,
									suggestions: cells.recent.signal(),
									on_input: Engine.handle(|name| [cells.name.set(name), cells.untouched.set(Bool.False)]),
								},
							),
							if (base == github)
								Ui.secure_field(cells.token.signal(), { label: "GitHub token", placeholder: "Token (optional)", width: Fixed(160), on_input: Engine.handle(|token| [cells.token.set(token), cells.untouched.set(Bool.False)]) })
							else Ui.empty(),
							Ui.submit_button(cells.retry.signal().map(|again| if (again) "Retry" else "Load"), { icon: Symbol("arrow.clockwise") }),
						],
					),
					# Keep the polite status mounted so results speak without interrupting
					# the user or moving focus. Loading and decoding are visible only.
					Ui.status_text(idle.map2(message, |ready, text| if (ready) text else ""), { text: message_style }),
					Engine.when(idle, || Ui.empty(), || Ui.text(message, message_style)),
				],
			),
			Ui.hstack(
				{ align: Fill, width: Fill, height: Fill, spacing: 12 },
				[
					Ui.box(
						{ radius: 10, fill: ControlBackground, width: Fixed(224), height: Fill },
						Ui.scroll(
							{ opening_height: 370, padding: All(10), spacing: 9 },
							Engine.when(
								items.map(List.is_empty),
								|| Ui.text("Releases will appear here.", { color: SecondaryLabel, width: Fill, overflow: Wrap }),
								|| Engine.each(
									items.map(release_rows),
									|row| {
										item = row.item()
										active = item.map2(cells.selected.signal(), |r, id| r.id == id)
										Ui.vstack(
											{ align: Fill, width: Fill, spacing: 4 },
											[
												Ui.button(
													item.map(|r| r.name),
													{
														on_press: Engine.handle_by(item, |r, _| [cells.selected.set(r.id), cells.unopened.set("")]),
														width: Fill,
													},
												),
												Ui.hstack(
													{ align: Center },
													[
														Ui.text(item.map(|r| published(r.published_at, |ms| place.zone.offset_at(ms) ?? 0, place.region)), { style: Caption1, color: SecondaryLabel }),
														Ui.spacer(),
														Ui.text(active.map(|yes| if (yes) "Selected" else ""), { style: Caption1, weight: Medium, color: Accent }),
													],
												),
											],
										)
									},
								),
							),
						),
					),
					Ui.box(
						{ radius: 10, border: Line({ color: Separator, width: 1 }), fill: TextBackground, width: Fill, height: Fill },
						Ui.scroll(
							{ opening_height: 370, padding: All(16) },
							Engine.when(
								items.map(List.is_empty),
								|| Ui.text("Choose a release to read its notes and see the available files.", { color: SecondaryLabel, overflow: Wrap, width: Fill }),
								|| details(place, picked.map(|choice| choice ?? crash "The selected release must belong to the displayed page.")),
							),
						),
					),
				],
			),
			# tag::release-dock[]
			# Only the network transfer needs a Dock bar. Decoding, error
			# handling and cancellation all take the job out of Fetch.
			Ui.dock_tile({
				progress: cells.job.signal().map2(
					cells.progress.signal(),
					|job, progress|
						match job {
							Fetch(_) => progress
							_ => Idle
						},
				),
			}),
			# end::release-dock[]
			# tag::release-watch[]
			## All phases share this site. Returning to Fetch cancels the
			## old request and discards a superseded worker's answer.
			Engine.watch_latest(cells.job.signal(), |job| plan(base, job), Engine.react(answered).with_progress({ every_ms: 100 }, Engine.react_progress(receiving))),
			# end::release-watch[]
			# The first launch has nothing to open.
			Engine.watch(
				Engine.const({}),
				|_| if (loaded_before) [opener.ask({})] else [],
				Engine.react_by(cells.untouched.signal(), |untouched, _, answer| opened(untouched, answer)),
			),
			# The page is a convenience, so a full disk costs the next launch
			# its list and is not reported.
			Engine.watch_changes(
				cells.latest.signal(),
				|latest| match latest {
					Page(file) => [Files.store(latest_key, file)]
					NoPage => []
				},
				Engine.ignore({}),
			),
			Engine.watch_changes(cells.recent.signal(), |names| [Engine.command(Engine.storage_set(Local, { key: "recent", value: Str.join_with(names, "\n") }))], Engine.ignore({})),
		],
	)
}

release_rows : List(Release) -> Engine.Rows(Release)
release_rows = |items| Engine.Rows.from_list(items, |r| r.id.to_str()) ?? crash "Release.decode requires unique IDs."

Download : { index : U64, file : Release.Asset }

## Both the position and file name identify a download. Identical names
## within one release still have distinct rows.
downloads : Release -> Engine.Rows(Download)
downloads = |release| {
	rows = release.assets.map_with_index(|file, index| { index, file })
	Engine.Rows.from_list(rows, |item| "${item.index.to_str()}/${item.file.name}") ?? crash "Asset positions must be unique."
}

details : Place, Signal(Engine.StoreRoot(_), Release) -> Elem(Engine.StoreRoot(_))
details = |place, item| {
	kind = item.map(|r| r.status)
	Ui.vstack(
		{ align: Fill, width: Fill, spacing: 10 },
		[
			Ui.text(item.map(|r| r.name), { style: Title2, weight: Bold, overflow: Wrap, width: Fill }),
			Ui.hstack(
				{ align: Center, spacing: 10 },
				[
					Ui.box_s(kind.map(badge), Ui.text(kind.map(|s| if (s == Prerelease) "Prerelease" else "Stable"), { style: Caption1, weight: Bold })),
					Ui.text(item.map(|r| published(r.published_at, |ms| place.zone.offset_at(ms) ?? 0, place.region)), { color: SecondaryLabel }),
					Ui.text(item.map(|r| r.tag_name), { design: Monospaced, style: Caption1, overflow: TruncateMiddle, squeeze: Yield }),
					Ui.spacer(),
					Ui.status_text(cells.unopened.signal(), { text: { style: Caption1, color: SecondaryLabel } }),
					view_on_github(item),
				],
			),
			Ui.text("Release notes", { style: Headline }),
			Ui.text(item.map(|r| if (r.body.trim().is_empty()) "No release notes." else r.body), { width: Fill, overflow: Wrap }),
			Ui.text(item.map(|r| "Files (${r.assets.len().to_str()})"), { style: Headline }),
			Engine.when(
				item.map(|r| r.assets.is_empty()),
				|| Ui.text("No files attached.", { color: SecondaryLabel }),
				|| Engine.each(
					item.map(downloads),
					|row| {
						file = row.item().map(|d| d.file)
						Ui.hstack(
							{ align: Center, spacing: 6, width: Fill },
							[
								Ui.image("doc.zipper", { color: SecondaryLabel }),
								Ui.text(file.map(|f| f.name), { width: Fill, overflow: Wrap }),
								Ui.text(file.map(|f| Format.bytes(f.size_bytes, place.region)), { color: SecondaryLabel, design: MonospacedDigits, style: Caption1 }),
							],
						)
					},
				),
			),
		],
	)
}

badge : Release.ReleaseStatus -> Ui.BoxProps
badge = |status| {
	fill : Ui.Color
	fill = if (status == Prerelease) Adaptive({ light: 0xffe8bb, dark: 0x634204 }) else Adaptive({ light: 0xc9f3d9, dark: 0x145537 })
	{ fill, radius: 5, padding: Axes({ horizontal: 7, vertical: 3 }) }
}

## GitHub gives the time of a release in UTC. Show the day that it was for the user then,
## from the minutes that the user's clock was ahead.
published : Str, (I64 -> I32), Format.Region -> Str
published = |text, minutes_ahead, region| if (text.is_empty()) "Undated" else local_day(text, minutes_ahead).map_ok(|day| Format.date(day, region)) ?? text

local_day : Str, (I64 -> I32) -> Try(GregorianDate, _)
local_day = |text, minutes_ahead| {
	boundary = OffsetTimestamp.parse(text)?.boundary()?
	offset = FixedOffset.from_seconds(minutes_ahead(boundary.to_microseconds() // 1_000) * 60)
	{ before: day, .. } = offset.project({ boundary, calendar: Gregorian })?.to_gregorian_text()?.split_first("T")?
	GregorianDate.parse(day)
}

## A draft has no date, and a text that is no date stays as it is.
expect {
	ahead = |hours| |_| hours * 60
	late = "2026-01-02T20:00:00Z"
	published(late, ahead(0), Format.en_us) == "Jan 2, 2026" and published(late, ahead(11), Format.en_us) == "Jan 3, 2026" and published("2026-01-02T03:00:00Z", ahead(-5), Format.en_us) == "Jan 1, 2026"
		and published("", ahead(0), Format.en_us) == "Undated" and published("soon", ahead(0), Format.en_us) == "soon"
}
