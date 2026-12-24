import engine.EngineHost
import Engine
import GivenInternal
import ProgramCore
import ServiceWire

## What macOS asks of the running app, and commands that end it.
App := [].{

	## A link or files that a person opened with this app.
	##
	## - `UrlOpened(url)`: a link with one of the `url_schemes` in `macos.json`. Any
	##   website or app can send one with any text. Parse it strictly, and ask the
	##   person before a link deletes, sends or changes something.
	## - `FilesOpened(received)`: files from Finder, the Dock or another app, as a
	##   drop gives them. `refused` counts the folders, the files that cannot be read
	##   or that there was no room for, and every file if the app lacks
	##   `Grants.files`. All of them can be refused, so tell the person.
	## - `NotificationClicked({ tag, button })`: the person clicked a notification of
	##   `Notifications`, or pressed the button of it with this `id`. It can be from an
	##   earlier run or version of the app, so what the tag names can be gone. A press
	##   leaves the person in the app that they use, so say there what they must know.
	## - `Reopened`: the person clicked the app's icon in the Dock or opened the app
	##   again while none of its windows was on the screen or in the Dock. Show one.
	##
	## A link, files and a notification reach an app that hides its windows too. macOS
	## brings the app forward, except for a button, but shows no hidden window. To show one, write `Visible`
	## and send `Focus` with its name in the same turn, and load what it shows after that.
	Event : [UrlOpened(Str), FilesOpened(Engine.Received), NotificationClicked({ tag : Str, button : [Body, Button(Str)] }), Reopened]

	## Subscribe to what macOS asks the app to open. Each request arrives once, in a
	## turn of its own and in the order in which it was made. Only files on a volume
	## that does not answer let later requests pass. Once the app is certain to end,
	## those that still wait are lost. One that started the
	## app comes first, right after the first turn, so the app can still be
	## loading its data. Keep such a request until the data is there.
	##
	## Put one subscription at the root of the app. If there are several, the newest
	## gets each request. Without one, requests wait for the next subscription. The
	## same is true after `Refused`: this subscription was not made, and no request
	## is lost.
	events : () -> Engine.Ask(Event, [Refused])
	events = || EngineHost.service_ask(
		{
			kind: events_kind,
			payload: [],
			handles: [],
			policy: { dispose: Cancel, supersede: Cancel, keep_current: Allow, delivery: Subscription, exclusive: 0 },
			local_refusal: None,
		},
		|outcome| match outcome {
			Answered({ tag, payload, handles }) if tag == events_answer =>
				match read_event(payload, handles) {
					Ok(event) => Ok(event)
					Err(_) => crash "contract: App.events received a malformed request"
				}
			Refused => Err(Refused)
			_ => crash "contract: App.events received another service's answer"
		},
	)

	## Request termination as Command-Q does. An edited window with a close handler
	## holds it, and so does a leave guard.
	quit : () -> Engine.Command
	quit = || ServiceWire.app_command(232)

	## Let a quit go on, or begin one. In the turn of what the person does in a window,
	## it is their answer for this window. Sent later, it answers for nothing. Every window
	## that is still edited and has no answer is asked first.
	continue_quit : () -> Engine.Command
	continue_quit = || ServiceWire.app_command(233)

	## Cancel a held quit. This has no effect when there is no pending quit.
	cancel_quit : () -> Engine.Command
	cancel_quit = || ServiceWire.app_command(231)
}

events_kind : U16
events_kind = 224

events_answer : U16
events_answer = 256

## A byte for what was asked, then a link's text, the records of the files, or a tag
## with 0 for a click on the notification itself, or 1 and the button.
read_event : List(U8), List(EngineHost.HostHandle) -> Try(App.Event, [Malformed])
read_event = |bytes, handles|
	match bytes.get(0) {
		Ok(1) if handles.is_empty() => {
			(url, end) = ServiceWire.get_str(bytes, 1) ? |_| Malformed
			if (end == bytes.len()) Ok(UrlOpened(url)) else Err(Malformed)
		}
		Ok(2) => {
			received = GivenInternal.decode(bytes.drop_first(1), handles) ? |_| Malformed
			Ok(FilesOpened(received))
		}
		Ok(3) if handles.is_empty() => {
			(tag, end) = ServiceWire.get_str(bytes, 1) ? |_| Malformed
			match bytes.get(end) {
				Ok(0) if end + 1 == bytes.len() => Ok(NotificationClicked({ tag, button: Body }))
				Ok(1) => {
					(id, last) = ServiceWire.get_str(bytes, end + 1) ? |_| Malformed
					if (last == bytes.len()) Ok(NotificationClicked({ tag, button: Button(id) })) else Err(Malformed)
				}
				_ => Err(Malformed)
			}
		}
		Ok(4) if handles.is_empty() and bytes.len() == 1 => Ok(Reopened)
		_ => Err(Malformed)
	}

expect
	match read_event(ServiceWire.put_str([1], "roc-todos://task/42"), []) {
		Ok(UrlOpened(url)) => url == "roc-todos://task/42"
		_ => Bool.False
	}

expect
	match read_event(ServiceWire.put_str([3], "task-4").append(0), []) {
		Ok(NotificationClicked({ tag, button })) => tag == "task-4" and button == Body
		_ => Bool.False
	}

expect
	match read_event(ServiceWire.put_str(ServiceWire.put_str([3], "task-4").append(1), "done"), []) {
		Ok(NotificationClicked({ tag, button })) => tag == "task-4" and button == Button("done")
		_ => Bool.False
	}

expect
	match read_event([4], []) {
		Ok(Reopened) => Bool.True
		_ => Bool.False
	}

expect [[], [0], [3], [5], [4, 0], [1, 9, 0, 0, 0, 65], ServiceWire.put_str([1], "a").append(0), ServiceWire.put_str([3], "a"), ServiceWire.put_str([3], "a").append(1), ServiceWire.put_str([3], "a").concat([0, 0])].all(|bytes| read_event(bytes, []).is_err())

expect
	match read_event([2, 0, 0, 0, 0, 3, 0, 0, 0], []) {
		Ok(FilesOpened({ files: [], folders: [], refused })) => refused == 3
		_ => Bool.False
	}

## Each lifecycle command carries its own kind, an empty handle list and an empty body.
expect {
	[(App.cancel_quit(), 231.U8), (App.quit(), 232), (App.continue_quit(), 233)]
		.all(
			|(command, kind)| {
				view = || Engine.watch(Engine.const({}), |_| [Engine.command(command)], Engine.ignore({}))
				(_, batch, _) = (ProgramCore.driver(Engine.program(view)).init)([])
				frame = [33, kind, 0, 0, 0, 0, 0, 0, 0, 0, 0]
				var $at = 0
				while $at < batch.len() {
					if batch.sublist({ start: $at, len: frame.len() }) == frame {
						return Bool.True
					}
					$at = $at + 1
				}
				Bool.False
			},
		)
}
