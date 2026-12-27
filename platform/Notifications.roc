import engine.EngineHost
import Engine
import ServiceWire
import time.ClockTime
import time.GregorianDate

## Tell the person something outside the app's windows, now or at a set time. The
## app lists `Grants.notifications`, and the person allows it once.
##
## Every notification has a tag, the app's own name for it. Posting another with
## the same tag replaces the one that waits, and `App.events` gives the tag when the
## person clicks, with the button if they pressed one. macOS shows a notification also when the app is in front, or isn't
## running at its time. An app that doesn't want one to show doesn't post it.
Notifications := [].{

	## What the person decided. `NotAsked` is also the state after a dialog that was
	## closed without an answer. `Allowed` says that macOS takes notifications of the
	## app. The person can still turn off banners or sounds, or use a Focus.
	Permission : [NotAsked, Allowed, Denied]

	## The date and the time on the person's clock, to the second. It has no time
	## zone, so 9:00 stays 9:00 when the person travels. A time that the change to
	## summer time skips means the first moment after it, and of a time that comes
	## twice the first one counts.
	Moment : { day : GregorianDate, time : ClockTime }

	## A button that macOS shows with a notification. `App.events` gives its `id` when
	## the person presses it, also when that starts the app. Neither can be empty.
	Button : { id : Str, label : Str }

	## One notification. `tag` and `title` can't be empty. Other people can see a
	## notification on a locked screen, so leave private text out.
	##
	## Each button has an `id` of its own. A banner has room for the first two. Use the
	## same labels again where you can, because macOS learns each new group of buttons
	## before the post.
	Post := {
		tag : Str,
		title : Str,
		body : Str ?? "",
		sound : [DefaultSound, Silent] ?? DefaultSound,
		when : [Now, At(Moment)] ?? Now,
		buttons : List(Button) ?? [],
	}

	Change : [Put(Post), Remove(Str)]

	## A notification that macOS holds for the app, also from an earlier run. A tag
	## can be there twice, once shown and once waiting for a new time.
	Posted : { tag : Str, title : Str, body : Str, state : [Shown, Waiting(Moment)] }

	## A tag for which macOS did not do what was asked. `InPast`: its time had passed.
	## `TooManyWaiting`: there was no room for it, or it lost its place to a later
	## one. `Unavailable`: macOS didn't take it. `Invalid`: the tag, the title or a text of
	## a button is empty, or two buttons have the same `id`.
	## `NotRemoved`: macOS still held it two seconds after it was to be removed.
	Missing : { tag : Str, why : [InPast, TooManyWaiting, Unavailable, Invalid, NotRemoved] }

	## `NotGranted`: the app's grants don't list `Grants.notifications`. `NoBundle`:
	## the program runs outside an app bundle, as with `roc run macos dev`, and macOS
	## has notifications only for bundles. `Refused`: the page has too many requests
	## in flight.
	Error : [NotGranted, NoBundle, Refused]

	## Why nothing was posted. `NotAsked` and `Denied` are those of `Permission`.
	ChangeError : [NotAsked, Denied, NotGranted, NoBundle, Refused]

	PostError : [NotAsked, Denied, InPast, TooManyWaiting, Unavailable, Invalid, NotGranted, NoBundle, Refused]

	RemoveError : [NotRemoved, NotGranted, NoBundle, Refused]

	## How many notifications with a time can wait. This is the platform's own
	## limit. macOS may keep fewer, and an answer names each that it dropped. An app with
	## more posts the next ones first, and the others as those have passed.
	most_waiting : U64
	most_waiting = 64

	## Read what the person decided, without a dialog. They can change it in System
	## Settings at any time.
	permission : () -> Engine.Ask(Permission, Error)
	permission = || EngineHost.service_ask(request(permission_kind, [], Cancel), permission_outcome)

	## Ask the person. macOS shows its dialog the first time only and remembers the
	## answer. Ask when the person does something that needs it, such as setting the first
	## reminder, and not when the app starts. The dialog can stay open for a long time, so
	## wait for nothing else until the answer comes. It doesn't hold up Quit. Asking
	## again meanwhile gets the same answer.
	ask_permission : () -> Engine.Ask(Permission, Error)
	ask_permission = || EngineHost.service_ask(request(ask_kind, [], Cancel), permission_outcome)

	## What macOS holds for the app, and what the person's clock showed when it was read.
	## So an app can tell which of its own times have passed. One that is due just then
	## is `Shown`.
	posted : () -> Engine.Ask({ now : Moment, notifications : List(Posted) }, Error)
	posted = || EngineHost.service_ask(request(posted_kind, [], Cancel), posted_outcome)

	## Post one notification: `Notifications.post({ tag: "timer", title: "Time's up" })`.
	## `Ok` means that macOS took it, and not that the person saw it.
	post : Post -> Engine.Ask({}, PostError)
	post = |notification| Notifications.change([Put(notification)]).map(post_answer)

	## Take a notification back, whether it waits or is shown. It is also `Ok` when
	## there is none with this tag.
	remove : Str -> Engine.Ask({}, RemoveError)
	remove = |tag| Notifications.change([Remove(tag)]).map(remove_answer)

	## Make several changes, in this order and after all changes that were asked for
	## earlier. `Ok` lists what macOS did not do, also the tags of earlier posts that
	## lost their place. After `NotAsked` and `Denied` nothing was posted, and the
	## removals were made as far as macOS did them. The changes go on when the view that asked is
	## removed.
	change : List(Change) -> Engine.Ask(List(Missing), ChangeError)
	change = |changes| EngineHost.service_ask(request(change_kind, change_payload(changes), Keep), change_outcome)
}

permission_kind : U16
permission_kind = 208

ask_kind : U16
ask_kind = 209

change_kind : U16
change_kind = 210

posted_kind : U16
posted_kind = 211

request = |kind, payload, dispose| {
	kind,
	payload,
	handles: [],
	policy: { dispose, supersede: Cancel, keep_current: Allow, delivery: OneShot, exclusive: 0 },
	local_refusal: None,
}

## The number of changes, and then for each 0 and a tag, or 1, the tag, the title, the
## body, 1 for a sound, 0 or the moment after a 1, and the number of buttons with the
## `id` and the label of each.
change_payload : List(Notifications.Change) -> List(U8)
change_payload = |changes| changes.fold(
	ServiceWire.put_u32([], changes.len().to_u32_wrap()),
	|out, change| match change {
		Remove(tag) => ServiceWire.put_str(out.append(0), tag)
		Put({ tag, title, body, sound, when, buttons }) => {
			text = [tag, title, body].fold(out.append(1), ServiceWire.put_str).append(if (sound == Silent) 0 else 1)
			timed = match when {
				Now => text.append(0)
				At(moment) => put_moment(text.append(1), moment)
			}
			buttons.fold(ServiceWire.put_u32(timed, buttons.len().to_u32_wrap()), |all, { id, label }| ServiceWire.put_str(ServiceWire.put_str(all, id), label))
		}
	},
)

## The year, the month, the day of the month, and the second of that day.
put_moment : List(U8), Notifications.Moment -> List(U8)
put_moment = |out, { day, time }| {
	{ year, month, day: of_month } = day.to_fields()
	second = (time.to_microseconds_since_midnight() // 1_000_000).to_u32_wrap()
	ServiceWire.put_u32(ServiceWire.put_i64(out, year).append(month).append(of_month), second)
}

get_moment : List(U8), U64 -> Try((Notifications.Moment, U64), [Malformed])
get_moment = |bytes, at| {
	year = ServiceWire.get_i64(bytes, at) ? |_| Malformed
	month = bytes.get(at + 8) ? |_| Malformed
	of_month = bytes.get(at + 9) ? |_| Malformed
	second = ServiceWire.get_u32(bytes, at + 10) ? |_| Malformed
	day = GregorianDate.from_fields({ year, month, day: of_month }) ? |_| Malformed
	time = ClockTime.from_microseconds_since_midnight(second.to_i64() * 1_000_000) ? |_| Malformed
	Ok(({ day, time }, at + 14))
}

get_text : List(U8), U64 -> Try((Str, U64), [Malformed])
get_text = |bytes, at| ServiceWire.get_str(bytes, at).map_err(|_| Malformed)

## A list in an answer, which has nothing after it.
read_list : List(U8), U64, (List(U8), U64 -> Try((item, U64), [Malformed])) -> Try(List(item), [Malformed])
read_list = |bytes, from, read| {
	count = ServiceWire.get_u32(bytes, from) ? |_| Malformed
	var $left = count
	var $at = from + 4
	var $items = []
	while $left > 0 {
		(item, end) = read(bytes, $at)?
		$items = $items.append(item)
		$at = end
		$left = $left - 1
	}
	if ($at == bytes.len()) Ok($items) else Err(Malformed)
}

read_all_posted : List(U8) -> Try({ now : Notifications.Moment, notifications : List(Notifications.Posted) }, [Malformed])
read_all_posted = |bytes| {
	(now, at) = get_moment(bytes, 0)?
	Ok({ now, notifications: read_list(bytes, at, read_posted)? })
}

read_posted : List(U8), U64 -> Try((Notifications.Posted, U64), [Malformed])
read_posted = |bytes, at| {
	(tag, after_tag) = get_text(bytes, at)?
	(title, after_title) = get_text(bytes, after_tag)?
	(body, after_body) = get_text(bytes, after_title)?
	match bytes.get(after_body) {
		Ok(0) => Ok(({ tag, title, body, state: Shown }, after_body + 1))
		Ok(1) => {
			(moment, end) = get_moment(bytes, after_body + 1)?
			Ok(({ tag, title, body, state: Waiting(moment) }, end))
		}
		_ => Err(Malformed)
	}
}

read_missing : List(U8), U64 -> Try((Notifications.Missing, U64), [Malformed])
read_missing = |bytes, at| {
	(tag, end) = get_text(bytes, at)?
	why = match bytes.get(end) {
		Ok(1) => InPast
		Ok(2) => TooManyWaiting
		Ok(3) => Unavailable
		Ok(4) => Invalid
		Ok(5) => NotRemoved
		_ => return Err(Malformed)
	}
	Ok(({ tag, why }, end + 1))
}

bad_answer : Str -> value
bad_answer = |what| crash "contract: wrong outcome for ${what} of notifications"

permission_outcome : EngineHost.ServiceOutcome -> Try(Notifications.Permission, Notifications.Error)
permission_outcome = |outcome| match outcome {
	Refused => Err(Refused)
	Answered({ tag: 240, payload: [0], handles: [] }) => Ok(NotAsked)
	Answered({ tag: 240, payload: [1], handles: [] }) => Ok(Allowed)
	Answered({ tag: 240, payload: [2], handles: [] }) => Ok(Denied)
	Answered({ tag: 243, payload: [1], handles: [] }) => Err(NoBundle)
	Answered({ tag: 253, payload: [], handles: [] }) => Err(NotGranted)
	_ => bad_answer("the permission")
}

posted_outcome : EngineHost.ServiceOutcome -> Try({ now : Notifications.Moment, notifications : List(Notifications.Posted) }, Notifications.Error)
posted_outcome = |outcome| match outcome {
	Refused => Err(Refused)
	Answered({ tag: 242, payload, handles: [] }) => Ok(read_all_posted(payload) ?? bad_answer("the list"))
	Answered({ tag: 243, payload: [1], handles: [] }) => Err(NoBundle)
	Answered({ tag: 253, payload: [], handles: [] }) => Err(NotGranted)
	_ => bad_answer("the list")
}

change_outcome : EngineHost.ServiceOutcome -> Try(List(Notifications.Missing), Notifications.ChangeError)
change_outcome = |outcome| match outcome {
	Refused => Err(Refused)
	Answered({ tag: 241, payload, handles: [] }) => Ok(read_list(payload, 0, read_missing) ?? bad_answer("a change"))
	Answered({ tag: 243, payload: [1], handles: [] }) => Err(NoBundle)
	Answered({ tag: 243, payload: [2], handles: [] }) => Err(NotAsked)
	Answered({ tag: 243, payload: [3], handles: [] }) => Err(Denied)
	Answered({ tag: 253, payload: [], handles: [] }) => Err(NotGranted)
	_ => bad_answer("a change")
}

post_answer : Try(List(Notifications.Missing), Notifications.ChangeError) -> Try({}, Notifications.PostError)
post_answer = |answer| match answer {
	Ok([]) => Ok({})
	Ok([{ why, .. }, ..]) => match why {
		InPast => Err(InPast)
		TooManyWaiting => Err(TooManyWaiting)
		# A post removes nothing.
		Unavailable | NotRemoved => Err(Unavailable)
		Invalid => Err(Invalid)
	}
	Err(NotAsked) => Err(NotAsked)
	Err(Denied) => Err(Denied)
	Err(NotGranted) => Err(NotGranted)
	Err(NoBundle) => Err(NoBundle)
	Err(Refused) => Err(Refused)
}

remove_answer : Try(List(Notifications.Missing), Notifications.ChangeError) -> Try({}, Notifications.RemoveError)
remove_answer = |answer| match answer {
	Ok([]) => Ok({})
	Ok([{ why, .. }, ..]) => match why {
		NotRemoved => Err(NotRemoved)
		InPast | TooManyWaiting | Unavailable | Invalid => crash "contract: unexpected failure for a removal of notifications"
	}
	Err(NotAsked) | Err(Denied) => crash "contract: unexpected permission error for a removal of notifications"
	Err(NotGranted) => Err(NotGranted)
	Err(NoBundle) => Err(NoBundle)
	Err(Refused) => Err(Refused)
}

some_moment : Notifications.Moment
some_moment = {
	day: GregorianDate.parse("2028-02-29") ?? crash "bad day",
	time: ClockTime.parse("00:04:18") ?? crash "bad time",
}

## The bytes that the host reads.
expect change_payload([Remove("a"), Put({ tag: "b", title: "é" })]) == [2, 0, 0, 0, 0, 1, 0, 0, 0, 97, 1, 1, 0, 0, 0, 98, 2, 0, 0, 0, 195, 169, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0]
expect change_payload([Put({ tag: "b", title: "c", sound: Silent, when: At(some_moment) })]).drop_first(19) == [0, 1, 236, 7, 0, 0, 0, 0, 0, 0, 2, 29, 2, 1, 0, 0, 0, 0, 0, 0]
expect change_payload([Put({ tag: "b", title: "c", buttons: [{ id: "d", label: "é" }] })]).drop_first(21) == [1, 0, 0, 0, 1, 0, 0, 0, 100, 2, 0, 0, 0, 195, 169]

expect {
	text = |bytes, value| ServiceWire.put_str(bytes, value)
	shown = text(text(text(put_moment([], some_moment).concat([2, 0, 0, 0]), "a"), "b"), "").append(0)
	both = put_moment(text(text(text(shown, "a"), "c"), "d").append(1), some_moment)
	read = |payload| posted_outcome(Answered({ tag: 242, payload, handles: [] }))
	read(both) == Ok({ now: some_moment, notifications: [{ tag: "a", title: "b", body: "", state: Shown }, { tag: "a", title: "c", body: "d", state: Waiting(some_moment) }] })
		and read_all_posted(both.append(0)) == Err(Malformed)
		and read_all_posted(both.drop_last(1)) == Err(Malformed)
}

## What each answer means.
expect {
	missing = |why| Answered({ tag: 241, payload: ServiceWire.put_str([1, 0, 0, 0], "a").append(why), handles: [] })
	failed = |code| Answered({ tag: 243, payload: [code], handles: [] })
	denied = Answered({ tag: 253, payload: [], handles: [] })
	(post_answer(change_outcome(Answered({ tag: 241, payload: [0, 0, 0, 0], handles: [] }))) == Ok({})
		and [1, 2, 3, 4].map(|why| post_answer(change_outcome(missing(why)))) == [Err(InPast), Err(TooManyWaiting), Err(Unavailable), Err(Invalid)]
		and [1, 2, 3].map(|code| change_outcome(failed(code))) == [Err(NoBundle), Err(NotAsked), Err(Denied)]
		and [0, 1, 2].map(|word| permission_outcome(Answered({ tag: 240, payload: [word], handles: [] }))) == [Ok(NotAsked), Ok(Allowed), Ok(Denied)]
		and remove_answer(change_outcome(missing(5))) == Err(NotRemoved)
		and remove_answer(change_outcome(denied)) == Err(NotGranted)
		and [permission_outcome(failed(1)), permission_outcome(denied), permission_outcome(Refused)] == [Err(NoBundle), Err(NotGranted), Err(Refused)]
		and posted_outcome(failed(1)) == Err(NoBundle)
		and change_outcome(Refused) == Err(Refused))
}
