app [target] {
	pf: "../../../build/star/platform/test.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import pf.GrantHost
import pf.Grants
import pf.HostName
import pf.Tcp
import star.Bench
import star.Star

target = Star.suite([
	Bench.workload({
		name: "tcp-host",
		cases: [16, 32, 64, 128, 253],
		setup: host,
		run: HostName.any,
		max_growth: Linear,
	}),
	Bench.workload({
		name: "tcp-seal",
		cases: [1, 2, 4, 8, 16, 32, 64],
		setup: |count| Grants.use([Grants.tcp({ endpoints: (0.U64).until(count).map(|index| Exact("Node${(100 + index * 31 % 64).to_str()}.EXAMPLE", 993)).collect() })]),
		run: GrantHost.seal,
		max_growth: Linear,
	}),
	Bench.workload({
		name: "tcp-read",
		cases: [1_024, 16_384, 262_144, 1_048_576],
		setup: |count| List.repeat(0, count + 1),
		run: Tcp.decode_io,
		max_growth: Linear,
	}),
	Bench.workload({
		name: "tcp-line",
		cases: [1_024, 16_384, 262_144, 1_048_576],
		setup: |count| [0].concat(List.repeat('a', count)),
		run: Tcp.decode_line,
		max_growth: Linear,
	}),
])

## Labels of at most 63 bytes.
host : U64 -> Str
host = |length| Str.from_utf8_lossy((0.U64).until(length).map(|index| if ((index + 1) % 63 == 0 and index + 1 < length) '.' else 'A').collect())

expect HostName.any(host(253)).is_ok()
