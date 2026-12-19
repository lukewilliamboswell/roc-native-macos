---
title: Answer clocks, regional settings and a machine identifier with `System`
area: workers
kind: feature
size: M
depends_on: ["Take roc-signals engine 0.10.0 and own the platform's services", "Give a job its clocks and random bytes, pinned in specs", "Name packages in the platform and document how an app uses one", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/System.roc, platform/main.roc, host/System.swift, host/Effects.swift, host/Spec.swift, host/interfaces.json, tests/star/system, cli/Spec.roc, scripts/src/Spec.roc, examples/releases, tests/apps/system, docs/ui.adoc, docs/specs.adoc, docs/architecture.adoc]
---

Once this lands the page can ask for an elapsed-time mark, the user's
formatting conventions, formatted dates, random bytes and a stable machine
identifier. Today the page learns about the machine once, at boot: the
time, a 16-byte seed, the preferred languages and the zone's offsets
(`host/Boot.swift:119` to `:128`). It cannot format a date the way the
user's settings say, and it has no identifier to bind a licence to.

Each fact is a one-shot service request, which roc-signals has from 0.10.0
(`EngineHost.service_ask`), so this follows the upgrade.

## Proposed API

```roc
System := [].{
	## A mark on the same scale as a job's `mark_time!`.
	monotonic : {} -> Engine.Ask(Mark, [Refused])

	## The user's format locale as a BCP 47 tag (`"en-AU"`) and the time
	## zone's IANA identifier (`"Australia/Sydney"`).
	RegionalSettings : { format_locale : Str, zone : Str }
	regional_settings : {} -> Engine.Ask(RegionalSettings, [Refused])

	## The user's formatting conventions. Ask once and keep the answer in
	## state, so pure Roc can format numbers and dates in a view.
	LocaleInfo := {
		locale_tag : Str,
		decimal_separator : Str,
		grouping_separator : Str,
		grouping_size : U8,
		secondary_grouping_size : U8,
		negative_sign : Str,
		percent_symbol : Str,
		currency_code : Str,
		currency_symbol : Str,
		currency_decimals : U8,
		currency_positive_pattern : Str,
		currency_negative_pattern : Str,
		short_date_pattern : Str,
		short_time_pattern : Str,
		first_day_of_week : GregorianDate.Weekday,
	}
	locale_info : {} -> Engine.Ask(LocaleInfo, [Refused])

	FormattedTime : { date : Str, time : Str }
	TimestampProps := { zone : [Local, Utc] ?? Local, date : [ShortDate, LongDate] ?? ShortDate }

	## Format up to 64 instants, in milliseconds since 1970.
	format_timestamps : List(I64), TimestampProps -> Engine.Ask(List(FormattedTime), [TooLarge, Refused])

	## Up to 65,536 fresh random bytes.
	secure_random : U64 -> Engine.Ask(List(U8), [TooLarge, Refused])

	## 64 lowercase hex digits: the SHA-256 of this Mac's hardware UUID.
	machine_id : {} -> Engine.Ask(Str, [Unavailable, Refused])
}

saved_label : I64 -> Engine.Ask(List(System.FormattedTime), [TooLarge, Refused])
saved_label = |saved_ms| System.format_timestamps([saved_ms], { date: LongDate })
```

The names are Windows'. The shapes differ where the systems do:

- `zone` is a `Str`. Windows answers `[WindowsZone(Str), UnnamedZone]`
  because its zone names are its own and may be absent; `TimeZone.current`
  always has an identifier.
- `LocaleInfo` drops the fields that are Windows codes (`grouping` as
  `"3;0"`, `currency_positive_format : U8`, `first_day_of_week : U8`) for
  what Foundation reports: grouping sizes, the two currency patterns in
  Unicode number-pattern syntax, and roc-time's `GregorianDate.Weekday`.
  `platform/` defines no date type of its own. It adds
  `currency_code`. It has no `list_separator`, which macOS does not define.
- `Unavailable` and `TimedOut` are gone from every ask but `machine_id`.
  Foundation answers these on the main thread without waiting, so the host
  does not run them on another thread.
- `measure_labels!` is not ported: it measures text for the Windows scene.

## Host work

A new `host/System.swift` serves six service kinds, with Windows' numbers
(42 monotonic, 43 regional, 62 locale info, 44 format, 21 random, 61
machine id) and Windows' answer layouts wherever the fields agree. All six
answer on the main thread in the turn that asked.

- `monotonic`: the same `clock_gettime(CLOCK_MONOTONIC)` less the host's
  start value that a job's `mark_time!` reads.
- `regional_settings`: `Locale.current.identifier(.bcp47)` and
  `TimeZone.current.identifier`.
- `locale_info`: `Locale.current` for the separators and currency;
  `NumberFormatter` with the `.decimal` and `.currency` styles for
  `groupingSize`, `secondaryGroupingSize`, `minusSign`, `percentSymbol`,
  `maximumFractionDigits`, `positiveFormat` and `negativeFormat`;
  `DateFormatter` with short styles for the two patterns;
  `Calendar.current.firstWeekday`.
- `format_timestamps`: one `DateFormatter` for the date and one for the
  time, in `.current` or UTC.
- `secure_random`: `arc4random_buf`.
- `machine_id`: `gethostuuid` with a one-second wait, hashed with
  `CC_SHA256`, which the host already links. A failed call or an all-zero
  UUID answers `Unavailable`.

Catalog: `_gethostuuid` joins libSystem (evidence: `gethostuuid(2)` in
Apple's open-source Libc). `OBJC_CLASS_$_NSDateFormatter`,
`OBJC_CLASS_$_NSNumberFormatter` and `OBJC_CLASS_$_NSCalendar` join
Foundation, with whichever libswiftFoundation symbols the build's audit
names for `Locale`, `Calendar` and the formatters. No library is new.

No grant: these are facts about the user's own machine, as on Windows. The
`security` area may still want `machine_id` listed among what an app can
read.

In a spec nothing comes from the machine. `monotonic` reads the virtual
clock. The regional asks answer `en-US` and `UTC` unless setup says
`(locale "en-AU")` or `(time-zone "Australia/Sydney")`, which build a
`Locale` and a `TimeZone` by identifier. `secure_random` draws from a fixed
generator. `machine_id` answers `Unavailable` unless setup says
`(machine-id "…")`.

## Modelling

Quint. No model: each ask is answered on the main thread inside the turn
that made it, so nothing interleaves with it and the host keeps no state
between asks.

roc-star. `tests/star/system/correctness.roc` gains, over generated inputs:

- for any `LocaleInfo`, `RegionalSettings` and list of `FormattedTime`, the
  reader returns the value the test's mirror of the host layout encoded,
  with text fields of any UTF-8 including the empty string;
- a truncated answer is a contract crash and never a wrong value;
- `format_timestamps` on more than 64 instants is refused before it
  reaches the host and its payload is empty; on 64 or fewer the payload
  carries each instant in order;
- `secure_random` above 65,536 is refused the same way.

`tests/star/system/perf.roc` gains: building the `format_timestamps`
payload for `n` instants (1 to 64) and reading `n` formatted pairs, both
`max_growth: Linear`.

## Tests

Specs in a fixture app (`tests/apps/system`): the default `en-US`/`UTC`
answers; the same instant under `(locale "de-DE")` and
`(time-zone "Europe/Berlin")`; `(machine-id "abc")` shown, and
`Unavailable` without it; 65 instants answer `TooLarge`; two `monotonic`
asks either side of `(advance-time 250)` differ by 250.

## Documentation

- `docs/ui.adoc` (reference): a new section "The system" after "The environment at
  launch": each ask, its limit (64 instants, 65,536 bytes), what
  `LocaleInfo` holds, and what `machine_id` is derived from, with the
  advice not to log or send it unless the user's task needs it.
- `docs/specs.adoc`, "Setup" (reference): `(locale …)`, `(time-zone …)` and
  `(machine-id …)`, and the defaults a spec gets without them.
- `docs/architecture.adoc`, "Effects and threads" (explanation): that each of the six
  answers on the main thread. Their service kinds and answer layouts join
  the wire numbers chapter.
- Release notes: "`System` answers a monotonic mark, regional settings,
  formatted timestamps, random bytes and a machine identifier."

## Examples

Releases (`examples/releases`) shows each release's published time in the
user's own date and time format and its download counts with the user's
grouping separator. That needs `locale_info` once at boot and
`format_timestamps` for the visible rows, and the code that asks carries a
comment on why the answer is kept in state. One of its specs runs the same
list under `(locale "de-DE")`. `machine_id`, `secure_random` and
`monotonic` have no screen in any of the nine apps and are covered by
`tests/apps/system`; the manual's reference entry for `machine_id` says
what it is for (binding an offline licence).

`tests/apps/system` is the fixture for what the machine reports. This
issue creates it, and it is shared: "Read system load and the process
list with a Telemetry module", "Open serial ports from a worker job" and
"Exchange HID reports with a device from a worker job" each add a screen
to it. If one of those lands first, it creates the app and this issue
adds its screen.

## Open questions

- Hash the hardware UUID alone, or with the app's bundle identifier?
  Alone, two apps on one Mac see the same digest and can match their users.
  Windows hashes its `MachineGuid` alone. Recommendation: hash it with the
  bundle identifier when the app has one, and say so in the manual; an
  author who needs one id across their apps can ask for the unsalted form
  later.
- `gethostuuid` or IOKit's `IOPlatformUUID`? IOKit would be a new library
  in the catalog with five or more symbols. Recommendation: `gethostuuid`.

## References

- roc-native-windows `platform/System.roc`; `docs/apps.adoc`, "Read time
  and regional settings"; `docs/spec-runner.adoc` (`machine-id`).
- `gethostuuid(2)`:
  https://opensource.apple.com/source/Libc/Libc-583/man/gethostuuid.2.auto.html
- https://developer.apple.com/documentation/foundation/locale
- https://developer.apple.com/documentation/foundation/numberformatter
- https://developer.apple.com/documentation/foundation/dateformatter
- https://developer.apple.com/documentation/foundation/timezone
