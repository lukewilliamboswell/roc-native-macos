import engine.Engine
import engine.EngineHost
import ServiceWire
import Boot
import Environment
import FileInternal
import HttpInternal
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

	## Cache behavior selected for an HTTP request.
	Cache : ServiceWire.Cache

	## Credential policy carried by an HTTP request.
	Credentials : ServiceWire.Credentials

	## Configure an HTTP request. Method literals are checked and timeouts are per request.
	## A response with a body of more than `max_bytes`, 16 MiB unless you say otherwise, is `TooLarge`.
	HttpProps := { url : Str, method : ServiceWire.Method ?? "GET", headers : List((Str, Str)) ?? [], body : Str ?? "", timeout : [Unlimited, Ms(Engine.Milliseconds)] ?? Unlimited, cache : Cache ?? Default, credentials : Credentials ?? SameOrigin, max_bytes : U64 ?? 16_777_216 }

	## Configure a request that sends a file. `Content-Type` is the file's type, unless `headers` names one.
	UploadProps := { url : Str, method : ServiceWire.UploadMethod ?? "POST", headers : List((Str, Str)) ?? [], timeout : [Unlimited, Ms(Engine.Milliseconds)] ?? Unlimited, credentials : Credentials ?? SameOrigin, max_bytes : U64 ?? 16_777_216 }

	## The method of a request that sends a file: any but `GET` and `HEAD`, which have no body.
	UploadMethod : ServiceWire.UploadMethod

	## The HTTP request method, validated as an HTTP token.
	Method : ServiceWire.Method

	## An HTTP response: its status, its headers, and its body in a file. A worker job reads
	## the file. It is on the disk until the app lets go of it.
	Response : HttpInternal.Response

	## Why there is no response. A response with any status is no failure.
	HttpFailure : HttpInternal.HttpFailure

	## Worker faults reported by the host.
	WorkFault : WorkerRuntime.WorkFault

	## Send an HTTP request. The app classifies every returned status.
	http : HttpProps -> Engine.Ask(HttpInternal.Response, HttpInternal.HttpFailure)
	http = |HttpProps.({ method, url, headers, body, timeout, cache, credentials, max_bytes })| {
		head = ServiceWire.request_head({ method: method.text(), url, headers })
		http_ask(1, [], ServiceWire.put_str(head, body), { timeout, cache, credentials, max_bytes })
	}

	## Send a file, or a part of one, as the body of an HTTP request. The app never has the bytes.
	## A change to the file while it is sent doesn't reach the server. One before that is `FileUnreadable`.
	## `max_bytes` is for the answer, as in `http`.
	upload : FileInternal.File, UploadProps -> Engine.Ask(HttpInternal.Response, HttpInternal.HttpFailure)
	upload = |file, UploadProps.({ method, url, headers, timeout, credentials, max_bytes })| {
		head = ServiceWire.request_head({ method: method.text(), url, headers })
		{ handle, start, len } = FileInternal.file_range(file)
		http_ask(12, [handle], ServiceWire.put_u64(ServiceWire.put_u64(head, start), len), { timeout, cache: Default, credentials, max_bytes })
	}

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

http_ask : U16, List(EngineHost.HostHandle), List(U8), { timeout : [Unlimited, Ms(Engine.Milliseconds)], cache : ServiceWire.Cache, credentials : ServiceWire.Credentials, max_bytes : U64 } -> Engine.Ask(HttpInternal.Response, HttpInternal.HttpFailure)
http_ask = |kind, handles, request, policy| EngineHost.service_ask(
	{
		kind,
		payload: ServiceWire.request_policy(request, policy),
		handles,
		policy: { dispose: Keep, supersede: Cancel, keep_current: Allow, delivery: OneShotWithProgress, exclusive: 0 },
		local_refusal: None,
	},
	HttpInternal.http_answer,
)

ask : U16, List(U8), { disposal : [Cancel, Keep], delivery : [OneShot, Parts, Subscription, OneShotWithProgress] }, (EngineHost.ServiceOutcome -> Try(output, error)) -> Engine.Ask(output, error)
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

clock : U16, U32, [OneShot, Parts, Subscription, OneShotWithProgress] -> Engine.Ask(I64, [Refused, Unavailable])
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
