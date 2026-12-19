---
title: Port Format with its locale presets
area: pure-roc
kind: feature
size: M
depends_on: ["Name packages in the platform and document how an app uses one", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Format.roc, platform/main.roc, platform/test.roc, tests/star/format, docs/data.adoc, docs/controls.adoc, examples/checksum, examples/releases]
---

An app can write `1,234.50`, `$1.2M`, `-3.4%`, `12.4 MB`, `2 h 5 min` and `3 days ago` in the conventions of a named locale. Today an author formats every number by hand: the platform has no formatting module (`platform/main.roc:25`), and the host supplies only the preferred languages and the time zone at boot (`host/Boot.swift:165-211`). `Format` is a copy of the Windows platform's module, 1,287 lines of pure Roc there, and sharing it between the two platforms is later work. Its CSV writer and its date type are left behind, because roc-parser and roc-time already have both.

## Proposed API

```roc
Format := [].{
	## A locale's conventions for numbers, currency and lists.
	LocaleInfo := {
		locale_tag : Str,
		decimal_separator : Str,
		grouping_separator : Str,
		## Digits in each group, counted from the decimal point; the last
		## size repeats. `[3]` gives 1,234,567 and `[3, 2]` gives 12,34,567.
		grouping : List(U8),
		currency_symbol : Str,
		currency_decimals : U8,
		currency_position : [Before, BeforeSpaced, After, AfterSpaced],
		negative_sign : Str,
		percent_symbol : Str,
	}

	en_us, en_gb, en_au, en_in, de_de, fr_fr, ja_jp, iso : LocaleInfo

	number : F64, NumberProps -> Str
	integer : I64, IntProps -> Str
	compact : F64, CompactProps -> Str
	currency : F64, CurrencyProps -> Str
	percent : F64, PercentProps -> Str
	delta : F64, DeltaProps -> Str
	bytes : U64, BytesProps -> Str
	duration_ms : I64, DurationProps -> Str
	relative_time_ms : { now_ms : I64, target_ms : I64 }, RelativeTimeProps -> Str
	## A chart axis label for an instant, at a unit from `Millisecond` to `Year`.
	time_tick : I64, TimeTickUnit, TimeTickProps -> Str
}

TimeTickProps := { offset : FixedOffset ?? FixedOffset.from_seconds(0), locale : LocaleInfo ?? Format.en_us }
```

```roc
Ui.text(size.map(|n| Format.bytes(n, {})), {})
Format.currency(1234.5, { locale: Format.de_de })    # "1.234,50 €"
```

Function names and props are those of Windows (`platform/Format.roc:312-677` there). `LocaleInfo` differs in three ways, and the port changes the code that reads it:

- It is defined in `Format`. On Windows it is `System.LocaleInfo`, and `Format` imports `System` for that one type (`platform/Format.roc:14` there). This platform has no `System` module today, and `Format` does not wait for the one "Answer clocks, regional settings and a machine identifier with `System`" adds.
- `grouping` is a list of sizes. Windows carries the `GetLocaleInfoEx` string `"3;0"` and parses it on every call (`platform/Format.roc:956` there).
- `currency_position` is a tag. Windows carries the `LOCALE_ICURRENCY` code as a `U8` (`platform/Format.roc:386` there).

The Windows fields `short_date_pattern`, `short_time_pattern`, `first_day_of_week`, `currency_negative_format` and `list_separator` are dropped: no function of this `Format` reads them. The list separator was read only by the CSV writer (`platform/Format.roc:1143` there).

Three props are `Bool`s on Windows and name a closed set, so they become tags here: `grouping : [Grouped, Ungrouped]` on `NumberProps` and `IntProps`, and `compact : [Full, Compact]` on `CurrencyProps` (`platform/Format.roc:175`, `:187`, `:214` there).

Two parts of the Windows module are not copied:

- `csv_field`, `csv_row`, `csv_table` and `tsv_table` (`platform/Format.roc:719-751` there). An app writes CSV with roc-parser's `CSV.encode`, as "Name packages in the platform and document how an app uses one" shows.
- `CivilDateTime`, `utc_from_unix_ms`, `unix_ms_from_utc` and `date_iso` (`platform/Format.roc:296`, `:627-716` there). A date is roc-time's `GregorianDate`, whose `to_text` writes `2026-02-28`. `time_tick` still takes an instant in Unix milliseconds, which is what a chart's time axis holds, and reads its date and clock with roc-time's `FixedOffset.project`. Its offset prop is a `FixedOffset` where Windows takes minutes as an `I32`.

So `Format` imports roc-time, which the platform already names for its pickers.

## Host work

None. The presets make `Format` complete without the host. "Report the user's number and currency conventions to Format" adds the user's own locale.

## Modelling

Quint: this issue adds no host state, so it adds no model.

roc-star: a new family `tests/star/format/`.

`correctness.roc` holds these properties for every preset and generated value:

- `Format.number` output, with the grouping separator removed and the decimal separator replaced by `.`, parses to a value within half a unit of the last digit asked for.
- `Format.integer` round-trips exactly for every `I64`, including the minimum.
- Group sizes in the output match `grouping`, read from the decimal point.
- `Format.currency` places the symbol where `currency_position` says and never drops the sign.
- `Format.bytes` and `Format.compact` are monotonic: a larger value never formats to a smaller scaled number in the same unit.
- `time_tick` at `Day` names the same day as `GregorianDate.to_text` of the date roc-time gives for that instant and offset, for every millisecond from year 1 to 9999.
- `duration_ms` and `relative_time_ms` never answer an empty text, and a longer duration never names a smaller unit.

`perf.roc`: `number`, `currency` and `time_tick` over a list of n values are `Linear` in n. A formatter that rebuilds its separators per digit shows as worse than linear in the digit count, so one workload varies the magnitude from 10^1 to 10^18 with `max_growth: Linear`.

## Tests

`Format` has 11 `expect`s on Windows. Those for numbers, currency, sizes and durations come with it and run in the gate's `test` stage. The one that round-trips `CivilDateTime` (`platform/Format.roc:1250-1268` there) is rewritten to check `time_tick` against dates made with roc-time. No spec is needed.

## Documentation

- `docs/data.adoc`, a new section "Format" (reference): each function with its props and defaults, the eight presets, how a compact number rounds, the units `bytes` uses, and the rule that `Format` never guesses a locale: the author passes one.
- `docs/controls.adoc`: a how-to, "Show numbers, sizes and times", written against Checksum. It says which function suits which quantity and where an app keeps its locale.
- Release note: "New module `Format`: numbers, currency, percentages, sizes, durations and relative times in a named locale."

## Examples

- Checksum (`examples/checksum`), which replaces `file-inspector`: file sizes with `Format.bytes` and modification times with `Format.relative_time_ms`.
- Releases (`examples/releases`), which replaces `http-fetch`: asset sizes with `Format.bytes`, download counts with `Format.compact`, and the time a download took with `Format.duration_ms`.

Both replace formatting an author would otherwise write by hand and copy. The reader learns that each quantity has one call, and the comments beside each say what to change for another unit or precision.

## Open questions

- Should the presets stay once the host reports the user's locale? Recommendation: yes. A report that must read the same on every Mac names its locale, and specs need a locale that doesn't depend on the machine.

## References

- Windows: `platform/Format.roc`, `platform/System.roc` (`LocaleInfo`), `docs/guide-forms-and-formatting.adoc` ("Format numbers, units, and CSV synchronously").
- roc-time 0.6.0: `package/GregorianDate.roc` (`to_text`), `package/FixedOffset.roc:61` (`project`), `package/PosixBoundary.roc:28` (`from_microseconds`).
- roc-parser 8.0.0: `package/CSV.roc:380-456` (`WriteProps`, `encode_record`, `encode`).
