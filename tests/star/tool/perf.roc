app [target] {
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
	tool: "../../../cli/test.roc",
}

import star.Bench
import star.Star
import tool.Universal

sizes : List(U64)
sizes = [32_768, 65_536, 131_072, 262_144, 524_288, 1_048_576]

target = Star.suite([
	Bench.workload({
		name: "universal-merge",
		cases: sizes,
		setup: programs,
		run: Universal.merge,
		measure: Bench.input(|input| { bytes: input.fold(0, |total, program| total + program.len()) }),
		max_growth: Linear,
	}),
])

## Each slice has a complete little-endian MH_EXECUTE header followed by synthetic payload.
programs : U64 -> List(List(U8))
programs = |size| {
	arm = [0xCF, 0xFA, 0xED, 0xFE, 12, 0, 0, 1, 0, 0, 0, 0, 2, 0, 0, 0]
	intel = [0xCF, 0xFA, 0xED, 0xFE, 7, 0, 0, 1, 3, 0, 0, 0, 2, 0, 0, 0]
	[arm, intel].map(|header| header.concat(List.repeat(0, 16)).concat(List.repeat(0xA5, size - 32)))
}

## For these page-multiple inputs, the fat file holds both slices plus one arm64 page of padding and header.
expect sizes.all(
	|size| Universal.merge(programs(size)).map_ok(|bytes| bytes.len()) == Ok(2 * size + 16_384),
)
