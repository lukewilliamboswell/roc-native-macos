---
title: Port Format with its locale presets
area: pure-roc
kind: feature
size: M
depends_on: ["Name packages in the platform and document how an app uses one", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Format.roc, platform/main.roc, platform/test.roc, tests/star/format, docs/data.adoc, docs/controls.adoc, docs/search-config.tsv, examples/checksum, examples/releases]
---

An app can write `1,234.50`, `$1.2M`, `-3.4%`, `12.4 MB`, `2 h 5 min` and `3 days ago` in the conventions of a named locale. Today an author formats every number by hand: the platform has no formatting module (`platform/main.roc:25`), and the host supplies only the preferred languages and the time zone at boot (`host/app/Boot.swift`). `Format` is a copy of `roc-native-windows`'s module (1,287 lines there); sharing it between both platforms is deferred work. Its CSV writer and its date type are left behind, because `roc-parser` and `roc-time` already have both.

## Proposed API

```roc
Format := [].{
	## A locale's conventions for numbers, currency and lists.
	## Validated at construction so `grouping` sizes are 1..9 and
	## `currency_decimals <= 9`.
	LocaleInfo :: {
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
	}.{
		from_parts : {
			locale_tag : Str,
			decimal_separator : Str,
			grouping_separator : Str,
			grouping : List(U8),
			currency_symbol : Str,
			currency_decimals : U8,
			currency_position : [Before, BeforeSpaced, After, AfterSpaced],
			negative_sign : Str,
			percent_symbol : Str,
		} -> Try(LocaleInfo, [InvalidLocale])
		is_eq : _
		to_hash : _
	}

	en_us, en_gb, en_au, en_in, de_de, fr_fr, ja_jp, iso : LocaleInfo

	NumberProps := { locale : LocaleInfo ?? Format.en_us, decimals : U8 ?? 2, grouping : [Grouped, Ungrouped] ?? Grouped, sign : [Auto, Always, ExceptZero] ?? Auto }
	IntProps := { locale : LocaleInfo ?? Format.en_us, grouping : [Grouped, Ungrouped] ?? Grouped, sign : [Auto, Always, ExceptZero] ?? Auto }
	CompactProps := { locale : LocaleInfo ?? Format.en_us, decimals : U8 ?? 1, sign : [Auto, Always, ExceptZero] ?? Auto }
	CurrencyProps := { locale : LocaleInfo ?? Format.en_us, compact : [Full, Compact] ?? Full, decimals : [LocaleDefault, Fixed(U8)] ?? LocaleDefault }
	PercentProps := { locale : LocaleInfo ?? Format.en_us, decimals : U8 ?? 1, sign : [Auto, Always, ExceptZero] ?? Auto }
	DeltaProps := { locale : LocaleInfo ?? Format.en_us, decimals : U8 ?? 1, unit : Str ?? "" }
	BytesProps := { locale : LocaleInfo ?? Format.en_us, decimals : U8 ?? 1 }
	DurationProps := { locale : LocaleInfo ?? Format.en_us }
	RelativeTimeProps := { locale : LocaleInfo ?? Format.en_us }
	TimeTickProps := { unit : TimeTickUnit, offset : FixedOffset ?? FixedOffset.from_seconds(0), locale : LocaleInfo ?? Format.en_us }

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
	time_tick : I64, TimeTickProps -> Str
}
```

```roc
Ui.text(size.map(|n| Format.bytes(n, {})), {})
Format.currency(1234.5, { locale: Format.de_de })    # "1.234,50 €"
```

Function names and props follow `roc-native-windows` (`roc-native-windows/platform/Format.roc:312-677`). `LocaleInfo` differs in three ways, and the port updates the code that reads it:

- It is defined in `Format` as an opaque `::` type with `from_parts` validation. On Windows it is `System.LocaleInfo`, and `Format` imports `System` for that one type (`roc-native-windows/platform/Format.roc:14`). Here `Format` does not depend on `System`.
- `grouping` is a list of sizes (`1..9`, empty means ungrouped). Windows carries the `GetLocaleInfoEx` string `"3;0"` and parses it on every call (`roc-native-windows/platform/Format.roc:956`).
- `currency_position` is a tag. Windows carries the `LOCALE_ICURRENCY` code as a `U8` (`roc-native-windows/platform/Format.roc:386`).

The Windows fields `short_date_pattern`, `short_time_pattern`, `first_day_of_week`, `currency_negative_format` and `list_separator` are dropped: no function of `Format` reads them.

Three props are `Bool`s on Windows and name closed sets here: `grouping : [Grouped, Ungrouped]` on `NumberProps` and `IntProps`, `compact : [Full, Compact]` on `CurrencyProps`, and `sign : [Auto, Always, ExceptZero]` (`roc-native-windows/platform/Format.roc:175`, `:187`, `:214`).

## Boundary and numeric rules

- Non-finite floats (`NaN`, `+Inf`, `-Inf`) in `number`, `compact`, `currency`, `percent`, and `delta`: format deterministically as `"NaN"`, `"∞"`, and `"-∞"` (using `locale.negative_sign` for `-∞`, never crashing or looping).
- Negative zero (`-0.0`): normalizes to `0.0` before formatting so `-0.0` never renders `"-0.00"` or `"-$0.00"`.
- `I64.min` (`-9_223_372_036_854_775_808`): `integer`, `duration_ms`, and `relative_time_ms` convert via `I128` or unsigned magnitude arithmetic before negating, avoiding signed overflow traps.
- `decimals`: capped safely (e.g., `<= 9`) when formatting floats so large `U8` values like `255` cannot allocate absurd zero pads.
- `bytes`: uses base-1000 macOS Finder/SI units (`B`, `KB`, `MB`, `GB`, `TB`), formatting `0` as `"0 B"`.
- `duration_ms` and `relative_time_ms`: handle `0` (`"0 ms"` / `"just now"`), negative deltas (`duration_ms` prefixes `negative_sign`; `relative_time_ms` formats future vs past), and `I64.min` safely without overflow.
- `time_tick`: validates/clamps timestamps cleanly across years `1..9999` through `roc-time`'s `FixedOffset.project` without crashing on extreme `I64` values.

Two parts of the Windows module are not copied:

- `csv_field`, `csv_row`, `csv_table` and `tsv_table` (`roc-native-windows/platform/Format.roc:719-751`). An app writes CSV with `roc-parser`'s `CSV.encode`.
- `CivilDateTime`, `utc_from_unix_ms`, `unix_ms_from_utc` and `date_iso` (`roc-native-windows/platform/Format.roc:296`, `:627-716`). Dates use `roc-time`'s `GregorianDate`, and `time_tick` takes `TimeTickProps` (merging `unit : TimeTickUnit` and `offset : FixedOffset` into the props record so `time_tick` stays a 2-argument function instead of 3 positional arguments). So `Format` imports `roc-time`, which the platform already pins.

## Host work

None. The presets make `Format` complete without the host. "Report the user's number and currency conventions to Format" maps the user's own locale into `Format.LocaleInfo`.

## Modelling

Quint: this issue adds no host state, so it adds no model.

roc-star: a new family `tests/star/format/`.

`correctness.roc` holds these properties for every preset and generated value (including `0`, `-0.0`, `I64.min`, `NaN`, `±Inf`, and `decimals = 0..9`):

- `Format.number` output on finite inputs, with the grouping separator removed and the decimal separator replaced by `.`, parses to a value within half a unit of the last digit asked for, and never outputs `"-0"` or crashes on `NaN`/`±Inf`.
- `Format.integer` round-trips exactly for every `I64`, including `I64.min`.
- Group sizes in the output match `grouping`, read from the decimal point, and `LocaleInfo.from_parts` rejects `[0]` or invalid decimals without crashing.
- `Format.currency` places the symbol where `currency_position` says and never drops the sign.
- `Format.bytes` and `Format.compact` are monotonic: a larger value never formats to a smaller scaled number in the same unit.
- `time_tick` at `Day` names the same day as `GregorianDate.to_text` of the date `roc-time` gives for that instant and offset, for every millisecond from year 1 to 9999, and never crashes outside that range.
- `duration_ms` and `relative_time_ms` never answer an empty text, handle negative durations and `I64.min` without overflow, and a longer duration never names a smaller unit.

`perf.roc`: `number`, `currency` and `time_tick` over a list of n values (64 to 65,536) are `Linear` in n. A formatter that rebuilds its separators per digit shows as worse than linear in the digit count, so one workload varies the magnitude from `10^1` to `10^18` with `max_growth: Linear`.

## Tests

`Format` has 11 `expect`s on Windows (with `##` doc comments). Those for numbers, currency, sizes and durations come with it, expanded with negative and edge cases (`NaN`, `±Inf`, `-0.0`, `I64.min`, `LocaleInfo.from_parts` rejection), and run in the gate's `test` stage. The `CivilDateTime` round-trip (`roc-native-windows/platform/Format.roc:1250-1268`) is rewritten to check `time_tick` against dates made with `roc-time`. No spec is needed.

## Documentation

- `docs/data.adoc`, a new section "Format" (reference): each function with its props and defaults, the eight presets, `LocaleInfo.from_parts`, `NaN`/`Inf`/`-0.0` behavior, how a compact number rounds, the base-1000 units `bytes` uses, and the rule that `Format` never guesses a locale: the author passes one.
- `docs/controls.adoc`: a how-to, "Show numbers, sizes and times", written against Checksum (`[specs=…]`). It says which function suits which quantity and where an app keeps its locale.
- `docs/search-config.tsv`: add `term` rows for `Format` and `Format.LocaleInfo`.
- Release note: "New module `Format`: numbers, currency, percentages, sizes, durations and relative times in a named locale."

## Examples

- Checksum (`examples/checksum`), which replaces `file-inspector`: file sizes with `Format.bytes` and modification times with `Format.relative_time_ms`.
- Releases (`examples/releases`), which replaces `http-fetch`: asset sizes with `Format.bytes`, download counts with `Format.compact`, and the time a download took with `Format.duration_ms`.

Both replace formatting an author would otherwise write by hand and copy. The reader learns that each quantity has one call, and the comments beside each say what to change for another unit or precision.

## Decisions

- Retain the eight static presets (`en_us`, `en_gb`, `en_au`, `en_in`, `de_de`, `fr_fr`, `ja_jp`, `iso`) permanently after host locale reporting lands, so machine-readable exports and deterministic specs stay independent of the runner's System Settings.

## Performance

- **What can grow:** Values formatted in one turn (table cells, axis ticks, list rows) and the digits of one number. A formatter's cost must not depend on how many values came before it or on how many presets exist.
- **Record:** A spec of Checksum or Releases that shows formatted values, and `tests/star/format/perf.roc`, `Linear` in values from 64 to 65,536 and in magnitude.
- **Expected cost:** A small fixed number of allocations per formatted value; measure it and bound it with `expect-allocations-at-most` in the app's spec. Changing one value in a list formats that row alone: `attr-apply` is 1 and nothing else is formatted again. Nothing is formatted for rows the list has not built. A job that answers a page of rows formats them there, and an export formats every row in its job.
- **Look for:** Formatting a whole column in one signal when one cell changed. Building separator strings or a `LocaleInfo` on each call. Joining one string per digit group.
- **Queries:** `turns` and `allocations` for the handler that changes the value.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `platform/Format.roc` is exposed in `platform/main.roc` and `platform/test.roc`, defining opaque `LocaleInfo` (`from_parts` validation, derived `is_eq : _`, `to_hash : _`), all eight presets, closed-tag props (`Grouped`/`Ungrouped`, `Full`/`Compact`, `Auto`/`Always`/`ExceptZero`), and all formatting functions using `roc-time`.
- [ ] All formatters handle `NaN`, `±Inf`, `-0.0`, `I64.min`, `0`, extreme `decimals`, and out-of-range timestamps safely without crashing or overflowing.
- [ ] Module `expect`s (with `##` doc comments) and `tests/star/format/{correctness,perf}.roc` (`max_growth: Linear` over 64..65,536 values and `10^1..10^18` magnitudes) pass.
- [ ] `examples/checksum` and `examples/releases` adopt `Format`, `docs/data.adoc`, `docs/controls.adoc`, `docs/search-config.tsv`, and release notes are updated, and `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- Windows: `platform/Format.roc`, `platform/System.roc` (`LocaleInfo`), `docs/guide-forms-and-formatting.adoc` ("Format numbers, units, and CSV synchronously").
- roc-time 0.6.0: `package/GregorianDate.roc` (`to_text`), `package/FixedOffset.roc:61` (`project`), `package/PosixBoundary.roc:28` (`from_microseconds`).
- roc-parser 8.0.0: `package/CSV.roc:380-456` (`WriteProps`, `encode_record`, `encode`).
