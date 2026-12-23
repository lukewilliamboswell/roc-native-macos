app [target] {
	pf: "../../../build/star/platform/test.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import pf.GrantHost
import pf.Grants
import pf.HostName
import pf.ServiceWire
import pf.Tcp
import star.Fuzz
import star.Star

target = Star.suite([
	Fuzz.target_with({
		name: "tcp-hosts",
		generator: host_cases,
		test: |case| check(host_properties(case), "A host has more than one written form"),
		show: Str.inspect,
		examples: [Fuzz.example({ name: "loopback", revision: "1", make: || { groups: [0, 0, 0, 0, 0, 0, 0, 1], label: 7, form: 0, other: "::1" } })],
	}),
	Fuzz.target_with({
		name: "tcp-grants",
		generator: grant_cases,
		test: |case| check(grant_properties(case), "A list of endpoints admits something else than a plain loop"),
		show: Str.inspect,
		examples: [Fuzz.example({ name: "each-form", revision: "1", make: || { entries: [0, 65, 130, 200], host: 1, port: 1 } })],
	}),
	Fuzz.target_with({
		name: "tcp-answers",
		generator: answer_cases,
		test: |case| check(answer_properties(case), "An answer of the host has another tag"),
		show: Str.inspect,
		examples: [Fuzz.example({ name: "limit", revision: "1", make: || { number: 256, code: 61, bytes: [1, 2] } })],
	}),
])

check : Bool, Str -> Fuzz.Outcome
check = |ok, failure| if (ok) Fuzz.keep else crash failure

HostCase : { groups : List(U16), label : U16, form : U8, other : Str }

host_cases : Fuzz.Generator(HostCase)
host_cases = { groups: Fuzz.list(Fuzz.u16, 8), label: Fuzz.u16, form: Fuzz.u8, other: Fuzz.str }.Fuzz

## Any way to write one address or name gives one form, and that form is its own.
host_properties : HostCase -> Bool
host_properties = |{ groups, label, form, other }| {
	# Small and zero groups are common, so that runs of zeros of every length come.
	full = groups.concat(List.repeat(0, 8 - groups.len())).map(|group| if (group % 3 == 0) 0 else if (group % 3 == 1) group % 20 else group)
	long = Str.join_with(full.map(hex4), ":")
	short = Str.join_with(full.map(hex), ":")
	written = if (form % 3 == 0) long else if (form % 3 == 1) short.with_ascii_uppercased() else "[${long}]"
	address = HostName.any(written)
	name = "node${label.to_str()}.example"
	names = [name, "${name}.", name.with_ascii_uppercased()]
	address == HostName.any(short)
		and own_form(address)
		and names.all(|text| HostName.any(text) == Ok(name))
		and own_form(HostName.any(other))
		and HostName.any("${short}%en0") == Err(InvalidHost)
		and ["", ".", "*", "*.example.com", "http://example.com", "example.com:80", "127.1", "0x7f.1", "::ffff:127.0.0.1", ":::"].all(|text| HostName.any(text) == Err(InvalidHost))
		and HostName.any("LocalHost.") == Ok("localhost")
}

own_form : Try(Str, [InvalidHost]) -> Bool
own_form = |parsed| match parsed {
	Ok(text) => HostName.any(text) == Ok(text) and HostName.any(text.with_ascii_uppercased()) == Ok(text)
	Err(InvalidHost) => True
}

hex : U16 -> Str
hex = |group| {
	digits = hex4(group)
	bare = digits.to_utf8().fold([], |kept, byte| if (kept.is_empty() and byte == '0') kept else kept.append(byte))
	if (bare.is_empty()) "0" else Str.from_utf8_lossy(bare)
}

hex4 : U16 -> Str
hex4 = |group| Str.from_utf8_lossy(
	[4096, 256, 16, 1].map(
		|unit| {
			digit = (group // unit % 16).to_u8_wrap()
			if (digit < 10) digit + '0' else digit - 10 + 'a'
		},
	),
)

GrantCase : { entries : List(U8), host : U8, port : U8 }

grant_cases : Fuzz.Generator(GrantCase)
grant_cases = { entries: Fuzz.list(Fuzz.u8, 66), host: Fuzz.u8, port: Fuzz.u8 }.Fuzz

grant_properties : GrantCase -> Bool
grant_properties = |{ entries, host, port }| {
	listed = entries.map(endpoint)
	sealed = GrantHost.seal(Grants.use([Grants.tcp({ endpoints: listed })]))
	wanted = (host_text(host % 16), 1 + (port % 4).to_u16())
	match sealed {
		Ok(bytes) => match decode(bytes) {
			Ok(found) => found.len() == entries.len() and admits(found, wanted) == admits(listed.map(plain), wanted)
			Err(_) => False
		}
		Err(problem) => entries.len() > 64 or repeats(listed.map(plain)) and !GrantHost.explain(problem).is_empty()
	}
}

## Four forms of host in 16, four ports, and the two forms without a host.
endpoint : U8 -> [Exact(Str, U16), AnyHostOn(U16), AnyEndpoint]
endpoint = |seed| if (seed < 128) Exact(host_text(seed % 16).with_ascii_uppercased(), 1 + (seed // 16 % 4).to_u16()) else if (seed < 254) AnyHostOn(1 + (seed % 4).to_u16()) else AnyEndpoint

host_text : U8 -> Str
host_text = |index| if (index == 0) "localhost" else if (index == 1) "::1" else "node${index.to_str()}.example"

Entry : { form : U8, host : Str, port : U16 }

plain : [Exact(Str, U16), AnyHostOn(U16), AnyEndpoint] -> Entry
plain = |granted| match granted {
	Exact(host, port) => { form: 0, host: host.with_ascii_lowercased(), port }
	AnyHostOn(port) => { form: 1, host: "", port }
	AnyEndpoint => { form: 2, host: "", port: 0 }
}

admits : List(Entry), (Str, U16) -> Bool
admits = |list, (host, port)| list.any(
	|entry| match entry.form {
		0 => entry.host == host and entry.port == port
		1 => entry.port == port
		_ => True
	},
)

repeats : List(Entry) -> Bool
repeats = |list| Set.from_list(list).len() < list.len()

## Read the sealed table as the host does, independently of its encoder.
decode : List(U8) -> Try(List(Entry), [InvalidTable])
decode = |bytes| {
	# One feature, its number and size, and the number of endpoints.
	if bytes.take_first(5) != [1, 0, 0, 0, 5] {
		return Err(InvalidTable)
	}
	count = ServiceWire.get_u32(bytes, 9) ? |_| InvalidTable
	var $offset = 13.U64
	var $found = []
	for _ in (0.U32).until(count) {
		form = bytes.get($offset) ? |_| InvalidTable
		(host, end) = ServiceWire.get_str(bytes, $offset + 1) ? |_| InvalidTable
		low = bytes.get(end) ? |_| InvalidTable
		high = bytes.get(end + 1) ? |_| InvalidTable
		$found = $found.append({ form, host, port: low.to_u16() + high.to_u16().shl_wrap(8) })
		$offset = end + 2
	}
	if ($offset == bytes.len()) Ok($found) else Err(InvalidTable)
}

AnswerCase : { number : U64, code : U32, bytes : List(U8) }

answer_cases : Fuzz.Generator(AnswerCase)
answer_cases = { number: Fuzz.u64, code: Fuzz.u32, bytes: Fuzz.list(Fuzz.u8, 40) }.Fuzz

answer_properties : AnswerCase -> Bool
answer_properties = |{ number, code, bytes }| {
	eight = ServiceWire.put_u64([], number)
	four = |source| [source].concat(ServiceWire.put_u32([], code))
	signed = code.to_i32_wrap()
	ascii = bytes.map(|byte| byte % 128)
	openings = [
		([0].concat(eight), Ok(number)),
		([64], Err(NameNotFound)),
		([65], Err(Refused)),
		([66], Err(Unreachable)),
		([67], Err(TimedOut)),
		([68].concat(eight), Err(TooManyConnections({ limit: number }))),
		([69].concat(four(0)), Err(Unavailable(NoFixture))),
		([69].concat(four(1)), Err(Unavailable(Posix(signed)))),
		([69].concat(four(2)), Err(Unavailable(Dns(signed)))),
		([70], Err(InvalidEndpoint)),
		([71], Err(LocalNetworkDenied)),
		([253], Err(NotGranted)),
		([254], Err(WrongContext)),
	]
	encrypted = [
		([0].concat(eight), Ok(number)),
		([79].concat(four(1)), Err(Tls(UnknownIssuer))),
		([79].concat(four(2)), Err(Tls(Expired))),
		([79].concat(four(3)), Err(Tls(NameMismatch))),
		([79].concat(four(4)), Err(Tls(InvalidRoots))),
		([79].concat(four(5)), Err(Tls(HandshakeFailed(signed)))),
		([64], Err(NameNotFound)),
		([65], Err(Refused)),
		([66], Err(Unreachable)),
		([67], Err(TimedOut)),
		([68].concat(eight), Err(TooManyConnections({ limit: number }))),
		([69].concat(four(3)), Err(Unavailable(Tls(signed)))),
		([70], Err(InvalidEndpoint)),
		([71], Err(LocalNetworkDenied)),
		([253], Err(NotGranted)),
		([254], Err(WrongContext)),
	]
	talks = [
		([0].concat(bytes), Ok(bytes)),
		([48], Err(Closed)),
		([72], Err(Closed)),
		([74], Err(Reset)),
		([75], Err(TimedOut)),
		([76].concat(eight), Err(TooLarge({ limit: number }))),
		([77].concat(four(1)), Err(Unavailable(Posix(signed)))),
		([254], Err(WrongContext)),
	]
	lines = [
		([0].concat(ascii), Ok(Str.from_utf8_lossy(ascii))),
		([0, 0xff].concat(ascii), Err(BadUtf8)),
		([78].concat(bytes), Err(Unended(bytes))),
		([48], Err(Closed)),
		([72], Err(Closed)),
		([74], Err(Reset)),
		([75], Err(TimedOut)),
		([76].concat(eight), Err(TooLarge({ limit: number }))),
		([77].concat(four(1)), Err(Unavailable(Posix(signed)))),
		([254], Err(WrongContext)),
	]
	openings.all(|(answer, tag)| Tcp.decode_opened(answer) == tag) and encrypted.all(|(answer, tag)| Tcp.decode_opened_tls(answer) == tag) and talks.all(|(answer, tag)| Tcp.decode_io(answer) == tag) and lines.all(|(answer, tag)| Tcp.decode_line(answer) == tag)
}

expect host_properties({ groups: [0x2001, 0xdb8, 0, 0, 1, 0, 0, 1], label: 1, form: 1, other: "" })
expect grant_properties({ entries: [0, 65, 130, 255], host: 1, port: 1 })
expect grant_properties({ entries: List.repeat(5, 2), host: 1, port: 1 })
expect answer_properties({ number: 256, code: 0xffff_ffff, bytes: [] })
