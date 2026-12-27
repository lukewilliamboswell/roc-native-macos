import engine.EngineHost
import Engine
import FileInternal
import GrantHost
import ServiceWire

## Hand a link or a file to the app that macOS chooses for it, or show files in
## Finder.
##
## A request goes on when the view that made it is removed, so a button can also
## close its sheet.
Workspace := [].{

	## Open a URL in its default app, such as a web page in the person's browser. The
	## app lists the scheme in `Grants.open_urls`. `Ok` means that macOS gave the URL to
	## an app, not that a page has loaded. Requests reach macOS in the order in which they were
	## made.
	##
	## `NotGranted`: the grant does not list the scheme. `InvalidUrl`: this is no
	## absolute URL, a web address has no host, or it is over 4,096 bytes. Encode a space or a letter outside of
	## ASCII first, as in `mailto:ada@example.com?subject=Two%20words`. `NotOpened`:
	## macOS found no app for it, or could not open it. `Refused`: the page has too many
	## requests in flight. One that `Engine.on_post` sends waits instead.
	open_url : Str -> Engine.Ask({}, [NotGranted, InvalidUrl, NotOpened, Refused])
	open_url = |url|
		if is_url(url) {
			EngineHost.service_ask(request(url_kind, ServiceWire.put_str([], url), [], None), url_outcome)
		} else {
			EngineHost.service_ask(request(url_kind, [], [], Refused([])), |_| Err(InvalidUrl))
		}

	## Open a file in its default app, as a double-click in Finder does. The app lists
	## `Grants.open_files`. `Ok` means that macOS gave the file to an app.
	##
	## The app opens the file that is there now, with what another app has changed since.
	## A file that was renamed or moved is found, and one that was replaced, as many
	## apps do when they save, is the new file at that place. A range that `slice` made stands for its whole file.
	##
	## `FileGone`: nothing is there any more. `NotSaved`: a worker job built the file,
	## `Files.stored` or `Files.asset` gave it, or it is a pasted picture or a promised file, so the person has no such file. Save it with
	## `Files.save_file`, and open the file in its answer. The others are those of
	## `open_url`.
	open_file : Engine.File -> Engine.Ask({}, [NotGranted, FileGone, NotSaved, NotOpened, Refused])
	open_file = |file| EngineHost.service_ask(request(file_kind, [], [handle(file)], None), file_outcome)

	## Show 1 to 256 files in Finder, selected in their folders. The app lists
	## `Grants.files`. The files are found as `open_file` finds them.
	##
	## `missing` counts the files that are not shown because they are gone or were never
	## saved. When none can be shown, the answer is `FileGone`, or `NotSaved` when the
	## person had none of them.
	show_in_finder : List(Engine.File) -> Engine.Ask({ missing : U64 }, [NotGranted, NoFiles, TooManyFiles, FileGone, NotSaved, Refused])
	show_in_finder = |files|
		if files.is_empty() {
			EngineHost.service_ask(request(show_kind, [], [], Refused([])), |_| Err(NoFiles))
		} else if files.len() > max_files {
			EngineHost.service_ask(request(show_kind, [], [], Refused([])), |_| Err(TooManyFiles))
		} else {
			EngineHost.service_ask(request(show_kind, [], files.map(handle), None), show_outcome)
		}
}

max_url : U64
max_url = 4_096

max_files : U64
max_files = 256

url_kind : U16
url_kind = 228

file_kind : U16
file_kind = 229

show_kind : U16
show_kind = 230

## What nobody waits for any more still happens.
request = |kind, payload, handles, local_refusal| {
	kind,
	payload,
	handles,
	policy: { dispose: Keep, supersede: Cancel, keep_current: Allow, delivery: OneShot, exclusive: 0 },
	local_refusal,
}

handle = |file| FileInternal.file_range(file).handle

## Whether the text has the form of an absolute URL, in the characters that RFC 3986
## allows. The host reads the URL itself.
is_url : Str -> Bool
is_url = |text| {
	bytes = text.to_utf8()
	match text.split_first(":") {
		Ok({ before, .. }) => GrantHost.is_scheme(before) and bytes.len() <= max_url and bytes.all(is_url_byte)
		Err(_) => Bool.False
	}
}

is_url_byte : U8 -> Bool
is_url_byte = |byte| byte > ' ' and byte < 127 and !['"', '<', '>', '\\', '^', '`', '{', '|', '}'].contains(byte)

bad_answer : Str -> value
bad_answer = |what| crash "contract: wrong outcome for ${what}"

url_outcome : EngineHost.ServiceOutcome -> Try({}, [NotGranted, InvalidUrl, NotOpened, Refused])
url_outcome = |outcome| match outcome {
	Refused => Err(Refused)
	Answered({ tag: 260, payload: [], handles: [] }) => Ok({})
	Answered({ tag: 261, payload: [1], handles: [] }) => Err(InvalidUrl)
	Answered({ tag: 261, payload: [2], handles: [] }) => Err(NotOpened)
	Answered({ tag: 253, payload: [], handles: [] }) => Err(NotGranted)
	_ => bad_answer("a URL to open")
}

file_outcome : EngineHost.ServiceOutcome -> Try({}, [NotGranted, FileGone, NotSaved, NotOpened, Refused])
file_outcome = |outcome| match outcome {
	Refused => Err(Refused)
	Answered({ tag: 260, payload: [], handles: [] }) => Ok({})
	Answered({ tag: 261, payload: [2], handles: [] }) => Err(NotOpened)
	Answered({ tag: 261, payload: [3], handles: [] }) => Err(FileGone)
	Answered({ tag: 261, payload: [4], handles: [] }) => Err(NotSaved)
	Answered({ tag: 253, payload: [], handles: [] }) => Err(NotGranted)
	_ => bad_answer("a file to open")
}

## The number that is missing fits in two bytes, because a request has at most 256 files.
show_outcome : EngineHost.ServiceOutcome -> Try({ missing : U64 }, [NotGranted, NoFiles, TooManyFiles, FileGone, NotSaved, Refused])
show_outcome = |outcome| match outcome {
	Refused => Err(Refused)
	Answered({ tag: 260, payload: [low, high], handles: [] }) => Ok({ missing: low.to_u64() + high.to_u64() * 256 })
	Answered({ tag: 261, payload: [3], handles: [] }) => Err(FileGone)
	Answered({ tag: 261, payload: [4], handles: [] }) => Err(NotSaved)
	Answered({ tag: 253, payload: [], handles: [] }) => Err(NotGranted)
	_ => bad_answer("files to show")
}

expect [
	"https://example.com/a?b=c#d",
	"mailto:ada@example.com?subject=Two%20words",
	"HTTPS://EXAMPLE.COM",
	"x-apple.systempreferences:com.apple.Localization",
].all(is_url)

expect ![
	"",
	"example.com",
	":a",
	"1a:b",
	"https://example.com/two words",
	"https://example.com/é",
	"https://example.com/\n",
	"https://example.com/\"",
	"ht tp://example.com",
].any(is_url)

## The limit counts bytes.
expect {
	long = |count| "https://a/".concat(Str.repeat("b", count))
	is_url(long(4_086)) and !is_url(long(4_087))
}

## What each answer means.
expect {
	failed = |code| Answered({ tag: 261, payload: [code], handles: [] })
	denied = Answered({ tag: 253, payload: [], handles: [] })
	done = |payload| Answered({ tag: 260, payload, handles: [] })
	(url_outcome(done([])) == Ok({})
		and [1, 2].map(|code| url_outcome(failed(code))) == [Err(InvalidUrl), Err(NotOpened)]
		and url_outcome(denied) == Err(NotGranted)
		and url_outcome(Refused) == Err(Refused)
		and file_outcome(done([])) == Ok({})
		and [2, 3, 4].map(|code| file_outcome(failed(code))) == [Err(NotOpened), Err(FileGone), Err(NotSaved)]
		and file_outcome(denied) == Err(NotGranted)
		and show_outcome(done([44, 1])) == Ok({ missing: 300 })
		and [3, 4].map(|code| show_outcome(failed(code))) == [Err(FileGone), Err(NotSaved)]
		and show_outcome(denied) == Err(NotGranted))
}
