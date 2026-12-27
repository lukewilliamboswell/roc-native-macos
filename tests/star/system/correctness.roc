app [target] {
	pf: "../../../build/star/platform/test.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import pf.System
import star.Fuzz
import star.Star

target = Star.suite([
	Fuzz.target_with({
		name: "answers",
		generator: { earlier: Fuzz.list(Fuzz.u8, 8), later: Fuzz.list(Fuzz.u8, 8) }.Fuzz,
		test: |input| if (holds(number(input.earlier), number(input.later))) Fuzz.keep else crash "A clock's answer decoded to another value, or two marks disagree with their numbers",
		show: Str.inspect,
		examples: [
			Fuzz.example({ name: "equal", revision: "1", make: || { earlier: [7], later: [7] } }),
			Fuzz.example({ name: "largest", revision: "1", make: || { earlier: [], later: [255, 255, 255, 255, 255, 255, 255, 255] } }),
		],
	}),
])

## The number that the bytes make, from the most significant.
number : List(U8) -> U64
number = |bytes| bytes.fold(0, |sum, byte| sum * 256 + byte.to_u64())

## The host's answer that holds `value`.
answer : U64 -> List(U8)
answer = |value| {
	var $rest = value
	var $answer = [0]
	for _ in [1, 2, 3, 4, 5, 6, 7, 8] {
		$answer = $answer.append(($rest % 256).to_u8_wrap())
		$rest = $rest // 256
	}
	$answer
}

holds : U64, U64 -> Bool
holds = |first, second|
	match (System.mark_answer(answer(first)), System.mark_answer(answer(second))) {
		(Ok(a), Ok(b)) => {
			between = b.elapsed_ms_since(a)
			agrees = if (second < first) between == Err(OutOfOrder) else between.map_ok(|ms| first + ms) == Ok(second)
			agrees
				and a.is_lt(b) == (first < second)
				and a.is_lte(b) == (first <= second)
				and a.is_gt(b) == (first > second)
				and a.is_gte(b) == (first >= second)
				and Str.inspect(a) == "System.Mark(${first.to_str()} ms)"
				and System.wall_answer(answer(first)) == Ok(first.to_i64_wrap())
		}
		_ => False
	}
