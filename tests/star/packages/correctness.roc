app [target] {
	pf: "../../../build/star/platform/test.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
	time: "https://github.com/lukewilliamboswell/roc-time/releases/download/0.6.1/roc-time-BXJSgpnY5WHHL3ww6LnqE4M8K3uYU8p9G5bvvn2pdQAb.tar.zst",
}

import pf.DateProbe
import star.Fuzz
import star.Star
import time.GregorianDate

target = Star.suite([date_round_trip])

## The app constructs a date. The builder names GregorianDate through
## the platform's header, and the result must work as the app's type.
date_round_trip = Fuzz.target_with({
	name: "shared-date",
	generator: Fuzz.u8,
	test: |offset| if round_trip(offset) {
		Fuzz.keep
	} else {
		crash "The date changed in the platform table"
	},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "leap-day", revision: "1", make: || 1.U8 }),
	],
})

round_trip : U8 -> Bool
round_trip = |offset| {
	before = GregorianDate.parse("2024-02-28") ?? crash "Invalid start date"
	day = before.add_days(offset.to_i64()) ?? crash "Invalid test date"
	DateProbe.table(day).get(1.U64) == Ok(day)
}

## Leap day and the following month pass through the typed table.
expect round_trip(1) and round_trip(2)
