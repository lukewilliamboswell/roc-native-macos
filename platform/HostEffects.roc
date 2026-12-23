import engine.Engine
import engine.EngineHost
import ServiceWire
import Boot
import Environment
import FileInternal
import WorkerRuntime

## Pure authoring operations for the macOS host's general services: HTTP,
## clocks, storage and files.
HostEffects := [].{

	## Ask for the whole file's native URL. A range has no URL of its own.
	object_url = FileInternal.File.object_url

	## One file's result. `index` is its place in the list that was asked for.
	Digested : FileInternal.Digested

	## Ask for the SHA-256 digest of every file or range. The results come in
	## lists, in the order in which the files finish, until each file has
	## answered once. No files answer once, with an empty list.
	sha256 : List(FileInternal.File) -> Engine.Ask(List(Digested), [Refused])
	sha256 = FileInternal.sha256

	## Read a file or range as bytes, subject to [ReadProps] and the host limit.
	read_bytes = FileInternal.File.read_bytes

	## Read UTF-8 text with the same limits as [read_bytes].
	read_utf8 = FileInternal.File.read_utf8

	## Cache behavior selected for an HTTP request.
	Cache : ServiceWire.Cache

	## Credential policy carried by an HTTP request.
	Credentials : ServiceWire.Credentials

	## Configure a text HTTP request. Method literals are checked and timeouts are per request.
	HttpProps := { url : Str, method : ServiceWire.Method ?? "GET", headers : List((Str, Str)) ?? [], body : Str ?? "", timeout : [Unlimited, Ms(Engine.Milliseconds)] ?? Unlimited, cache : Cache ?? Default, credentials : Credentials ?? SameOrigin }

	## The HTTP request method, validated as an HTTP token.
	Method : ServiceWire.Method

	## An HTTP response with its status, ordered headers and text body.
	Response : ServiceWire.Response

	## Transport failures before an HTTP response is available.
	HttpFailure : ServiceWire.HttpFailure

	## Transport failures and unsuccessful HTTP statuses.
	HttpError : [Network(Str), Timeout, Status(U16), Refused]

	## Worker faults reported by the host.
	WorkFault : WorkerRuntime.WorkFault

	## Send an HTTP request. The app classifies every returned status.
	http : HttpProps -> Engine.Ask(ServiceWire.Response, ServiceWire.HttpFailure)
	http = |HttpProps.({ method, url, headers, body, timeout, cache, credentials })| {
		head = ServiceWire.request_head({ method: method.text(), url, headers })
		payload = ServiceWire.request_policy(ServiceWire.put_str(head, body), { timeout, cache, credentials })
		ask(1, payload, { disposal: Keep, delivery: OneShotWithProgress }, ServiceWire.http_answer)
	}

	## Read the body of a successful HTTP response.
	http_body : HttpProps -> Engine.Ask(Str, HttpError)
	http_body = |props| HostEffects.http(props).map(
		|answer| match answer {
			Ok({ status, body, .. }) if status >= 200 and status < 300 => Ok(body)
			Ok({ status, .. }) => Err(Status(status))
			Err(Network(reason)) => Err(Network(reason))
			Err(Timeout) => Err(Timeout)
			Err(Refused) => Err(Refused)
		},
	)

	## Read a fresh sample of the declared boot facts.
	environment : {} -> Engine.Ask(Boot.Facts, EnvironmentError)
	environment = Environment.snapshot

	## Why the host could not provide a fresh environment sample.
	EnvironmentError : Environment.Error

	## Subscribe to changes since boot. Read the initial match with `boot_media`.
	## Use `environment({})` for another sample.
	media_changes : Str -> Engine.Ask(Bool, [Refused])
	media_changes = Environment.media_changes

	## Sample the wall clock once after the requested delay.
	timer : U32 -> Engine.Ask(I64, [Refused, Unavailable])
	timer = |delay| clock(3, delay, OneShot)

	## Sample the wall clock each time the live interval fires. A tick whose
	## wall clock cannot be read delivers `Unavailable`; the interval keeps running.
	interval : Engine.Milliseconds -> Engine.Ask(I64, [Refused, Unavailable])
	interval = |delay| clock(4, delay.to_u32(), Subscription)

	## Read a local storage value, distinguishing empty text from an absent key.
	storage_get : Str -> Engine.Ask(Str, [Missing, Refused])
	storage_get = |key| read_key(2, key)

	## Read a session storage value, distinguishing empty text from an absent key.
	session_get : Str -> Engine.Ask(Str, [Missing, Refused])
	session_get = |key| read_key(17, key)

	## Set a key in local or session storage.
	storage_set : [Local, Session], { key : Str, value : Str } -> Engine.Command
	storage_set = |store, { key, value }| EngineHost.service_command({ kind: if (store == Local) 102 else 104, payload: ServiceWire.put_str(ServiceWire.put_str([], key), value), handles: [] })

	## Remove a key from local or session storage.
	storage_remove : [Local, Session], Str -> Engine.Command
	storage_remove = |store, key| text_command(if (store == Local) 103 else 105, key)
}

ask : U16, List(U8), { disposal : [Cancel, Keep], delivery : [OneShot, Subscription, OneShotWithProgress] }, (EngineHost.ServiceOutcome -> Try(output, error)) -> Engine.Ask(output, error)
ask = |kind, payload, { disposal, delivery }, read| EngineHost.service_ask(
	{
		kind,
		payload,
		handles: [],
		policy: { dispose: disposal, supersede: Cancel, keep_current: Allow, delivery, exclusive: 0 },
		local_refusal: None,
	},
	read,
)

read_key : U16, Str -> Engine.Ask(Str, [Missing, Refused])
read_key = |kind, key| ask(kind, ServiceWire.put_str([], key), { disposal: Keep, delivery: OneShot }, read_storage)

text_command : U16, Str -> Engine.Command
text_command = |kind, value| EngineHost.service_command({ kind, payload: ServiceWire.put_str([], value), handles: [] })

clock : U16, U32, [OneShot, Subscription, OneShotWithProgress] -> Engine.Ask(I64, [Refused, Unavailable])
clock = |kind, delay, delivery| {
	if delay > 2147483647 {
		label = if (delivery == Subscription) "Interval" else "Timer"
		crash "contract: ${label}(${delay.to_str()}) exceeds 2147483647 ms"
	}
	ask(kind, ServiceWire.put_u32([], delay), { disposal: Cancel, delivery }, read_clock)
}

read_clock : EngineHost.ServiceOutcome -> Try(I64, [Refused, Unavailable])
read_clock = |result| match result {
	Answered({ tag: 5, payload: [a, b, c, d, e, f, g, h], handles: [] }) | Update({ tag: 5, payload: [a, b, c, d, e, f, g, h], handles: [] }) => {
		time = [a, b, c, d, e, f, g, h].fold_with_index(0.U64, |value, byte, index| value + byte.to_u64().shl_wrap((index * 8).to_u8_wrap()))
		Ok(time.to_i64_wrap())
	}
	Answered({ tag: 84, payload: [], handles: [] }) | Update({ tag: 84, payload: [], handles: [] }) => Err(Unavailable)
	Refused => Err(Refused)
	_ => crash "contract: invalid clock service result"
}

read_storage : EngineHost.ServiceOutcome -> Try(Str, [Missing, Refused])
read_storage = |result| match result {
	Answered({ tag: 3, payload, handles: [] }) => Ok(read_text(payload))
	Answered({ tag: 4, payload: [], handles: [] }) => Err(Missing)
	Refused => Err(Refused)
	_ => crash "contract: invalid storage service result"
}

read_text : List(U8) -> Str
read_text = |bytes| Str.from_utf8(bytes) ?? crash "contract: the service result is not UTF-8"

## Current time carries all eight little-endian bytes, including negative times.
expect read_clock(Answered({ tag: 5, payload: List.repeat(255, 8), handles: [] })) == Ok(-1)

## A firing whose wall clock could not be read is a result, not a contract error.
expect read_clock(Answered({ tag: 84, payload: [], handles: [] })) == Err(Unavailable)

## A present empty string and a missing key have distinct results.
expect {
	[
		read_storage(Answered({ tag: 3, payload: [], handles: [] })),
		read_storage(Answered({ tag: 4, payload: [], handles: [] })),
		read_storage(Refused),
	] == [Ok(""), Err(Missing), Err(Refused)]
}
