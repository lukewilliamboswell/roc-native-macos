app [target] {
	pf: "../../../build/star/platform/test.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import pf.GrantHost
import pf.Grants
import pf.ServiceWire
import star.Fuzz
import star.Star

target = Star.suite([
	Fuzz.target_with({
		name: "grant-origins",
		generator: origin_cases,
		test: |case| check(origin_properties(case), "An HTTP origin violated the grant grammar"),
		show: Str.inspect,
		examples: [Fuzz.example({ name: "default-port-and-dns-dot", revision: "1", make: || { scheme: 1, host: 0, port: 0, tail: 0, label: 7, other: "https://EXAMPLE.com.:443" } })],
	}),
	Fuzz.target_with({
		name: "grant-tables",
		generator: table_cases,
		test: |case| check(table_properties(case), "A grant table failed validation or canonical encoding"),
		show: Str.inspect,
		examples: [Fuzz.example({ name: "out-of-order-features", revision: "1", make: || { features: [3, 2, 1], origins: [9, 4, 7], mask: 0 } })],
	}),
])

check : Bool, Str -> Fuzz.Outcome
check = |ok, failure| if (ok) Fuzz.keep else crash failure

OriginCase : { scheme : U8, host : U8, port : U8, tail : U8, label : U16, other : Str }

origin_cases : Fuzz.Generator(OriginCase)
origin_cases = { scheme: Fuzz.u8, host: Fuzz.u8, port: Fuzz.u8, tail: Fuzz.u8, label: Fuzz.u16, other: Fuzz.str }.Fuzz

origin_properties : OriginCase -> Bool
origin_properties = |{ scheme, host, port, tail, label, other }| {
	(scheme_text, good_scheme) = choice([("http", True), ("hTTps", True), ("HTTP", True), ("ftp", False), ("", False)], scheme)
	lower = "node${label.to_str()}.example"
	upper = "Node${label.to_str()}.EXAMPLE"
	(host_text, good_host) = choice([(upper, True), ("${upper}.", True), ("127.0.0.1", True), ("127.1", False), ("0177.0.0.1", False), ("127.0.0.1.", False), ("[::1]", False), ("café.app", False), ("example.0x1", False), ("-edge.example", False), ("a..example", False)], host)
	(port_text, good_port) = choice([("", True), (":80", True), (":443", True), (":65535", True), (":0", False), (":080", False), (":65536", False), (":", False)], port)
	extra = choice(["", "/", "/path", "?q", "#f", "@evil.test", "%61", " "], tail)
	written = "${scheme_text}://${host_text}${port_text}${extra}"
	parsed = GrantHost.parse_origin(written)
	variant = "HTTPS://${upper}.:443"
	plain = "https://${lower}"
	duplicate = Grants.use([Grants.http({ origins: [plain, variant] })])
	(GrantHost.parse_origin(variant) == GrantHost.parse_origin(plain))
		and Grants.check(duplicate) == Err(RepeatedOrigin({ entry: 1, origin: variant }))
		and round_trip(other)
		and (
			if good_scheme and good_host and good_port and extra.is_empty() {
				parsed.is_ok() and round_trip(written)
			} else {
				parsed == Err(InvalidOrigin)
					and Grants.check(Grants.use([Grants.http({ origins: [written] })])) == Err(NotAnOrigin({ entry: 1, origin: written }))
			}
		)
}

choice : List(a), U8 -> a
choice = |options, index| options.get(index.to_u64() % options.len()) ?? crash "A fuzz choice needs an option"

round_trip : Str -> Bool
round_trip = |written| match GrantHost.parse_origin(written) {
	Ok(origin) => {
		text = origin_text(origin)
		GrantHost.parse_origin(text) == Ok(origin)
			and GrantHost.parse_origin(text).map_ok(origin_text) == Ok(text)
	}
	Err(InvalidOrigin) => True
}

origin_text : GrantHost.Origin -> Str
origin_text = |{ secure, host, port }| {
	scheme = if (secure == 0) "http" else "https"
	"${scheme}://${host}:${port.to_str()}"
}

TableCase : { features : List(U8), origins : List(U8), mask : U8 }

table_cases : Fuzz.Generator(TableCase)
table_cases = { features: Fuzz.list(Fuzz.u8, 6), origins: Fuzz.list(Fuzz.u8, 66), mask: Fuzz.u8 }.Fuzz

table_properties : TableCase -> Bool
table_properties = |{ features, origins, mask }| {
	raw = origins.map(|value| "https://node${value.to_str()}.example")
	written = if (mask % 5 == 0) raw.append("https://example.com/") else raw
	kinds = features.map(|value| (value % 12) + 1)
	config = Grants.use(kinds.map(|feature| grant(feature, written)))
	reordered = Grants.use(reversed(kinds).map(|feature| grant(feature, reversed(written))))
	sealed = GrantHost.seal(config)
	Grants.check(config) == sealed.map_ok(|_| {})
		and GrantHost.seal(Grants.use([Grants.http({ origins: [] })])).map_ok(decode_table) == Ok(Ok({ features: [1], origins: [] }))
		and (
			match sealed {
				Ok(bytes) => {
					expected = if (kinds.contains(1)) written.keep_oks(GrantHost.parse_origin) else []
					GrantHost.seal(reordered) == sealed
						and (
							match decode_table(bytes) {
								Ok(decoded) => decoded.features.len() == kinds.len()
									and decoded.features.all(|feature| kinds.contains(feature))
									and decoded.origins.len() == expected.len()
									and decoded.origins.all(|origin| expected.contains(origin))
								Err(_) => False
							}
						)
				}
				Err(problem) => problem_sentence(problem)
			}
		)
}

grant : U8, List(Str) -> Grants.Grant
grant = |feature, origins| match feature {
	1 => Grants.http({ origins: origins })
	2 => Grants.workers
	3 => Grants.audio
	4 => Grants.sqlite
	5 => Grants.tcp({ endpoints: [] })
	6 => Grants.cmd({ programs: [] })
	7 => Grants.files
	8 => Grants.clipboard
	9 => Grants.notifications
	10 => Grants.open_urls({ schemes: [] })
	11 => Grants.open_files
	_ => Grants.print
}

reversed : List(a) -> List(a)
reversed = |list| (0.U64).until(list.len()).map(|index| list.get(list.len() - 1 - index) ?? crash "Fuzz permutation index is in bounds").collect()

problem_sentence : Grants.Problem -> Bool
problem_sentence = |problem| {
	text = GrantHost.explain(problem)
	!text.is_empty() and text.split_on("\n").len() == 1 and !text.to_utf8().any(|byte| [0.U8, 10, 13].contains(byte))
}

Decoded : { features : List(U8), origins : List(GrantHost.Origin) }

## Read the sealed table as the C-ABI caller does, independently of its encoder.
decode_table : List(U8) -> Try(Decoded, [InvalidTable])
decode_table = |bytes| {
	count = read_u32(bytes, 0)?
	var $offset = 4.U64
	var $features = []
	var $origins = []
	for _ in (0.U64).until(count) {
		feature = bytes.get($offset) ? |_| InvalidTable
		size = read_u32(bytes, $offset + 1)?
		$offset = $offset + 5
		if $offset > bytes.len() or size > bytes.len() - $offset or ($features.last() ?? 0) >= feature {
			return Err(InvalidTable)
		}
		$features = $features.append(feature)
		match feature {
			1 => {
				$origins = decode_origins(bytes.sublist({ start: $offset, len: size }))?
			}
			2 | 3 | 4 | 7 | 8 | 9 | 11 | 12 if size == 0 => {}
			# tests/star/tcp has the endpoints, and platform/GrantHost.roc the programs and schemes.
			5 | 6 | 10 if size == 4 => {}
			_ => return Err(InvalidTable)
		}
		$offset = $offset + size
	}
	if ($offset == bytes.len()) Ok({ features: $features, origins: $origins }) else Err(InvalidTable)
}

decode_origins : List(U8) -> Try(List(GrantHost.Origin), [InvalidTable])
decode_origins = |bytes| {
	count = read_u32(bytes, 0)?
	var $offset = 4.U64
	var $origins = []
	for _ in (0.U64).until(count) {
		secure = bytes.get($offset) ? |_| InvalidTable
		if secure > 1 {
			return Err(InvalidTable)
		}
		(host, end) = ServiceWire.get_str(bytes, $offset + 1) ? |_| InvalidTable
		low = bytes.get(end) ? |_| InvalidTable
		high = bytes.get(end + 1) ? |_| InvalidTable
		port = low.to_u16() + high.to_u16().shl_wrap(8)
		$origins = $origins.append({ secure, host, port })
		$offset = end + 2
	}
	if ($offset == bytes.len()) Ok($origins) else Err(InvalidTable)
}

read_u32 : List(U8), U64 -> Try(U64, [InvalidTable])
read_u32 = |bytes, offset| ServiceWire.get_u32(bytes, offset).map_err(|_| InvalidTable).map_ok(U32.to_u64)

expect origin_properties({ scheme: 1, host: 0, port: 0, tail: 0, label: 7, other: "https://EXAMPLE.com.:443" })
expect table_properties({ features: [2, 1, 0], origins: [9, 4, 7], mask: 1 })
expect table_properties({ features: [0], origins: List.repeat(9, 65), mask: 1 })
expect table_properties({ features: [2, 5], origins: [], mask: 1 })
expect table_properties({ features: [6, 1], origins: [], mask: 1 })
expect table_properties({ features: [6, 6], origins: [], mask: 1 })
expect table_properties({ features: (0.U8).until(12).collect(), origins: [], mask: 1 })
expect table_properties({ features: [0], origins: [9, 9], mask: 1 })
expect table_properties({ features: [0], origins: [], mask: 0 })
