app [target] {
	pf: "../../../build/star/platform/test.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import pf.GrantHost
import pf.Grants
import star.Bench
import star.Star

host_lengths : List(U64)
host_lengths = [16, 32, 64, 128, 192, 253]

origin_counts : List(U64)
origin_counts = [1, 2, 4, 8, 16, 32, 64]

target = Star.suite([
	Bench.workload({
		name: "parse-origin",
		cases: host_lengths,
		setup: |length| "HTTPS://${name(length)}.:443",
		run: GrantHost.parse_origin,
		max_growth: Linear,
	}),
	Bench.workload({
		name: "seal-origins",
		cases: origin_counts,
		setup: |count| Grants.use([Grants.http({ origins: origins(count) })]),
		run: GrantHost.seal,
		max_growth: Linear,
	}),
])

## Limit each label to 63 bytes while keeping the total host length exact.
name : U64 -> Str
name = |length| {
	bytes : List(U8)
	bytes = (0.U64).until(length).map(|index| if ((index + 1) % 63 == 0 and index + 1 < length) '.' else 'A').collect()
	Str.from_utf8(bytes) ?? crash "The host benchmark constructs ASCII"
}

origins : U64 -> List(Str)
origins = |count| (0.U64).until(count).map(|index| "HTTPS://Node${(100 + (index * 31) % 64).to_str()}.EXAMPLE.:443").collect()

expect host_lengths.all(|length| name(length).to_utf8().len() == length and GrantHost.parse_origin("https://${name(length)}").is_ok())
expect origin_counts.all(|count| Grants.check(Grants.use([Grants.http({ origins: origins(count) })])) == Ok({}))
