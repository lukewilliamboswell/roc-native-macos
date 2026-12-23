import Hosted
import ServiceWire

## Private startup authority. The public module exposes the types without
## exposing their constructors, the canonical table or the hosted calls.
GrantHost := [].{
	Grant :: { data : [Http(List(Str)), Workers, Audio, Sqlite], register! : () => {} }
	Config :: { grants : List(Grant) }

	Problem := [
		ListedTwice({ entry : U64, grant : Str }),
		TooManyOrigins({ entry : U64, count : U64 }),
		NotAnOrigin({ entry : U64, origin : Str }),
		RepeatedOrigin({ entry : U64, origin : Str }),
	].{
		is_eq : _
	}

	Origin : { secure : U8, host : Str, port : U16 }

	config : List(Grant) -> Config
	config = |grants| { grants: grants }

	http : List(Str) -> Grant
	http = |origins| {
		data: Http(origins),
		register!: || registered(Hosted.register_http!()),
	}

	workers : Grant
	workers = {
		data: Workers,
		register!: || registered(Hosted.register_workers!()),
	}

	audio : Grant
	audio = {
		data: Audio,
		register!: || registered(Hosted.register_audio!()),
	}

	sqlite : Grant
	sqlite = {
		data: Sqlite,
		register!: || registered(Hosted.register_sqlite!()),
	}

	## Called by the host after validating the table, once at startup.
	register! : Config => {}
	register! = |configured| {
		for grant in configured.grants {
			(grant.register!)()
		}
	}

	## Encode immutable authority without running any of the registrations.
	seal : Config -> Try(List(U8), Problem)
	seal = |configured| {
		var $sections = Dict.empty()
		var $entry = 0.U64
		for grant in configured.grants {
			$entry = $entry + 1
			entry = $entry
			(feature, name) = match grant.data {
				Http(_) => (1.U8, "Grants.http")
				Workers => (2, "Grants.workers")
				Audio => (3, "Grants.audio")
				Sqlite => (4, "Grants.sqlite")
			}
			if $sections.contains(feature) {
				return Err(ListedTwice({ entry, grant: name }))
			}
			body = match grant.data {
				Http(origins) => seal_origins(entry, origins)?
				_ => []
			}
			$sections = $sections.insert(feature, body)
		}
		bytes = [1.U8, 2, 3, 4].fold(
			ServiceWire.put_u32([], $sections.len().to_u32_wrap()),
			|out, feature| match $sections.get(feature) {
				Ok(body) => ServiceWire.put_u32(out.append(feature), body.len().to_u32_wrap()).concat(body)
				Err(_) => out
			},
		)
		Ok(bytes)
	}

	## Parse precisely one origin, dropping ASCII case and an optional DNS dot.
	parse_origin : Str -> Try(Origin, [InvalidOrigin])
	parse_origin = |written| {
		(scheme, authority) = match written.split_on("://") {
			[scheme_text, authority_text] => (ascii_lower(scheme_text), authority_text)
			_ => return Err(InvalidOrigin)
		}
		(secure, default_port) = match scheme {
			"http" => (0.U8, 80.U16)
			"https" => (1, 443)
			_ => return Err(InvalidOrigin)
		}
		(host, port) = match authority.split_on(":") {
			[host_text] => (host_text, default_port)
			[host_text, port_text] => {
				parsed_port = decimal(port_text, 5, 65535)?
				if parsed_port == 0 {
					return Err(InvalidOrigin)
				}
				(host_text, parsed_port)
			}
			_ => return Err(InvalidOrigin)
		}
		canonical_host = parse_host(host)?
		Ok({ secure, host: canonical_host, port })
	}

	explain : Problem -> Str
	explain = |problem| match problem {
		ListedTwice({ entry, grant }) => "grants entry ${entry.to_str()} cannot be sealed: ${grant} is listed twice"
		TooManyOrigins({ entry, count }) => "grants entry ${entry.to_str()}, Grants.http, cannot be sealed: it lists ${count.to_str()} origins and the limit is 64"
		NotAnOrigin({ entry, origin }) => "grants entry ${entry.to_str()}, Grants.http, cannot be sealed: ${quote_origin(origin)} is not an exact origin; write a scheme, a host and an optional port, such as \"https://api.github.com\""
		RepeatedOrigin({ entry, origin }) => "grants entry ${entry.to_str()}, Grants.http, cannot be sealed: ${quote_origin(origin)} repeats an origin"
	}
}

## Keep malformed written origins on one line of the startup diagnostic.
quote_origin : Str -> Str
quote_origin = |arg| {
	shown = arg
		.replace_each("\\", "\\\\")
		.replace_each("\"", "\\\"")
		.replace_each("\u(0000)", "\\u(0000)")
		.replace_each("\r", "\\r")
		.replace_each("\n", "\\n")
		.replace_each("\u(000B)", "\\u(000B)")
		.replace_each("\u(000C)", "\\u(000C)")
		.replace_each("\u(0085)", "\\u(0085)")
		.replace_each("\u(2028)", "\\u(2028)")
		.replace_each("\u(2029)", "\\u(2029)")
	"\"${shown}\""
}

registered : U8 -> {}
registered = |status| match status {
	0 => {}
	254 => crash "grants can only be registered on the main thread at launch"
	_ => crash "the host returned an unknown grant registration status"
}

seal_origins : U64, List(Str) -> Try(List(U8), GrantHost.Problem)
seal_origins = |entry, origins| {
	if origins.len() > 64 {
		return Err(TooManyOrigins({ entry, count: origins.len() }))
	}
	var $seen = Dict.empty()
	var $parsed = []
	for written in origins {
		origin = GrantHost.parse_origin(written) ? |_| NotAnOrigin({ entry, origin: written })
		key = (origin.secure, origin.host, origin.port)
		if $seen.contains(key) {
			return Err(RepeatedOrigin({ entry, origin: written }))
		}
		$seen = $seen.insert(key, {})
		$parsed = $parsed.append(origin)
	}
	Ok($parsed.sort_with(compare_origin).fold(ServiceWire.put_u32([], origins.len().to_u32_wrap()), write_origin))
}

write_origin : List(U8), GrantHost.Origin -> List(U8)
write_origin = |out, { secure, host, port }|
	ServiceWire.put_str(out.append(secure), host).append(port.to_u8_wrap()).append(port.shr_zf_wrap(8).to_u8_wrap())

compare_origin : GrantHost.Origin, GrantHost.Origin -> [Before, Same, After]
compare_origin = |a, b|
	if a.secure < b.secure {
		Before
	} else if a.secure > b.secure {
		After
	} else {
		match compare_bytes(a.host.to_utf8(), b.host.to_utf8()) {
			Same => if (a.port < b.port) Before else if (a.port > b.port) After else Same
			order => order
		}
	}

compare_bytes : List(U8), List(U8) -> [Before, Same, After]
compare_bytes = |a, b| match (a, b) {
	([], []) => Same
	([], _) => Before
	(_, []) => After
	([x, .. as xs], [y, .. as ys]) => if (x < y) Before else if (x > y) After else compare_bytes(xs, ys)
}

parse_host : Str -> Try(Str, [InvalidOrigin])
parse_host = |written| {
	host = ascii_lower(written)
	name = host.drop_suffix(".")
	if name.is_empty() or name.to_utf8().len() > 253 {
		return Err(InvalidOrigin)
	}
	labels = name.split_on(".")
	last = labels.last() ?? ""
	if digit_label(last) {
		if host == name and labels.len() == 4 and labels.all(|label| decimal(label, 3, 255).is_ok()) {
			Ok(name)
		} else Err(InvalidOrigin)
	} else if hex_label(last) or !labels.all(dns_label) {
		Err(InvalidOrigin)
	} else Ok(name)
}

decimal : Str, U64, U32 -> Try(U16, [InvalidOrigin])
decimal = |text, width, maximum| {
	bytes = text.to_utf8()
	if bytes.is_empty() or bytes.len() > width or (bytes.len() > 1 and bytes.first() == Ok('0')) {
		return Err(InvalidOrigin)
	}
	var $value = 0.U32
	for byte in bytes {
		if !digit(byte) {
			return Err(InvalidOrigin)
		}
		$value = $value * 10 + (byte - '0').to_u32()
	}
	if ($value > maximum) Err(InvalidOrigin) else Ok($value.to_u16_wrap())
}

dns_label : Str -> Bool
dns_label = |label| {
	bytes = label.to_utf8()
	bytes.len() <= 63
		and alphanumeric(bytes.first() ?? 0)
		and alphanumeric(bytes.last() ?? 0)
		and bytes.all(|byte| alphanumeric(byte) or byte == '-')
}

digit_label : Str -> Bool
digit_label = |label| !label.is_empty() and label.to_utf8().all(digit)

## These labels can be interpreted as hexadecimal IPv4 parts by URL parsers.
hex_label : Str -> Bool
hex_label = |label| label.starts_with("0x") and label.to_utf8().drop_first(2).all(|byte| digit(byte) or (byte >= 'a' and byte <= 'f'))

digit : U8 -> Bool
digit = |byte| byte >= '0' and byte <= '9'

alphanumeric : U8 -> Bool
alphanumeric = |byte| digit(byte) or (byte >= 'a' and byte <= 'z')

ascii_lower : Str -> Str
ascii_lower = |text| Str.from_utf8(text.to_utf8().map(|byte| if (byte >= 'A' and byte <= 'Z') byte + 32 else byte)) ?? crash "ASCII case conversion preserves UTF-8"

## The same HTTP, worker and audio table is pinned in the Swift decoder tests.
expect {
	http = GrantHost.http(["HTTPS://EXAMPLE.COM.:443", "http://127.0.0.1:9"])
	table = [
		3,
		0,
		0,
		0,
		1,
		38,
		0,
		0,
		0,
		2,
		0,
		0,
		0,
		0,
		9,
		0,
		0,
		0,
		'1',
		'2',
		'7',
		'.',
		'0',
		'.',
		'0',
		'.',
		'1',
		9,
		0,
		1,
		11,
		0,
		0,
		0,
		'e',
		'x',
		'a',
		'm',
		'p',
		'l',
		'e',
		'.',
		'c',
		'o',
		'm',
		187,
		1,
		2,
		0,
		0,
		0,
		0,
		3,
		0,
		0,
		0,
		0,
	]
	GrantHost.seal(GrantHost.config([GrantHost.audio, http, GrantHost.workers])) == Ok(table)
}

expect GrantHost.explain(ListedTwice({ entry: 2, grant: "Grants.audio" })) == "grants entry 2 cannot be sealed: Grants.audio is listed twice"
expect GrantHost.explain(TooManyOrigins({ entry: 1, count: 65 })) == "grants entry 1, Grants.http, cannot be sealed: it lists 65 origins and the limit is 64"
expect GrantHost.explain(NotAnOrigin({ entry: 1, origin: "https://example.com/" })) == "grants entry 1, Grants.http, cannot be sealed: \"https://example.com/\" is not an exact origin; write a scheme, a host and an optional port, such as \"https://api.github.com\""
expect GrantHost.explain(RepeatedOrigin({ entry: 1, origin: "https://EXAMPLE.com." })) == "grants entry 1, Grants.http, cannot be sealed: \"https://EXAMPLE.com.\" repeats an origin"

expect {
	origin = "https://example.com/\u(0000)\r\n"
	explained = GrantHost.explain(NotAnOrigin({ entry: 1, origin }))
	!explained.to_utf8().any(|byte| [0.U8, 10, 13].contains(byte))
}

expect {
	many = GrantHost.http(List.repeat("https://example.com", 65))
	GrantHost.seal(GrantHost.config([GrantHost.workers, many])) == Err(TooManyOrigins({ entry: 2, count: 65 }))
}

expect GrantHost.seal(GrantHost.config([GrantHost.audio, GrantHost.workers, GrantHost.audio])) == Err(ListedTwice({ entry: 3, grant: "Grants.audio" }))

expect {
	first = "https://example.com"
	repeat = "HTTPS://EXAMPLE.COM.:443"
	GrantHost.seal(GrantHost.config([GrantHost.http([first, repeat])])) == Err(RepeatedOrigin({ entry: 1, origin: repeat }))
}
