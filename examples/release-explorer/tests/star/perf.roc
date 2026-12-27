app [target] {
	logic: "../../logic/main.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import logic.Outcome
import logic.Release
import star.Bench
import star.Star

## Keep the number of samples fixed as the transfer size grows. A batch
## makes the small calculation measurable. For parsing, double the number
## of distinct releases and the bytes of notes together.
target = Star.suite([
	Bench.workload({
		name: "update a download bar 64 times",
		cases: sizes,
		setup: |n| (1.U64).until(65).map(|sample| { done: sample * (n // 64), length: Known(n) }).collect(),
		run: |inputs| List.map(inputs, |input| Outcome.download(input.done, input.length)),
		max_growth: Constant,
	}),
	Bench.workload({
		name: "decode a release page",
		cases: sizes,
		setup: page,
		run: Release.decode,
		max_growth: Linear,
	}),
])

sizes : List(U64)
sizes = [1024, 2048, 4096, 8192, 16384, 32768, 65536, 131072, 262144, 524288, 1048576]

## Each entry consumes one KiB including a comma. Leave the last entry
## one byte shorter to allow for both brackets around the list.
page : U64 -> Str
page = |bytes| {
	count = bytes // 1024
	var $items = List.with_capacity(count)
	for i in (0.U64).until(count) {
		head = "{\"id\":${i.to_str()},\"tag_name\":\"release-${i.to_str()}\",\"body\":\""
		width = if (i == 0) 1022.U64 else 1023.U64
		filler = Str.repeat("R", width - head.count_utf8_bytes() - 2)
		$items = $items.append("${head}${filler}\"}")
	}
	"[${Str.join_with($items, ",")}]"
}

## The endpoint cases exercise the parser, not an early error exit.
expect [1024, 1048576].all(
	|bytes| {
		body = page(bytes)
		body.count_utf8_bytes() == bytes and Release.decode(body).map_ok(List.len) == Ok(bytes // 1024)
	},
)
