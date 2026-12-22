---
title: Report the user's number and currency conventions to Format
area: pure-roc
kind: feature
size: S
depends_on: ["Port Format with its locale presets", "Answer clocks, regional settings and a machine identifier with `System`", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/System.roc, platform/test.roc, tests/star/system, docs/controls.adoc, docs/services.adoc, docs/search-config.tsv, examples/checksum, examples/releases]
---

An app can format numbers and money the way the user set in System Settings, Language & Region, where a German user sees `1.234,50 €` and an Indian user `12,34,567`. "Port Format with its locale presets" formats in a locale the author names. The user's own conventions come from the host, which "Answer clocks, regional settings and a machine identifier with `System`" answers as `System.LocaleInfo`. This change turns that answer into a `Format.LocaleInfo`. Previously the host's boot facts carried the preferred languages and the time zone and no number conventions (`host/app/Boot.swift`).

The host reports facts: two group sizes, the separators and the currency pattern in Unicode number-pattern syntax. Two decisions happen in Roc, once at mount, so nothing parses a pattern while formatting:

- the list of group sizes from the primary and secondary size (`en-IN` reports `3` and `2` and groups as `12,34,567`; `0` primary gives `[]`, and `secondary == 0` or `secondary == primary` gives `[primary]`, clamped to `1..9`);
- the currency's position (`Before`, `BeforeSpaced`, `After`, `AfterSpaced`), from scanning unquoted pattern segments (stripping quoted `'...'` literals first) for where `¤` sits relative to digit placeholders (`0`/`#`) and whether an ASCII space (` `), U+00A0 NBSP, or U+202F narrow NBSP separates them (falling back cleanly to `Before` on malformed or empty patterns).

## Proposed API

```roc
System := [].{
	## The user's conventions as `Format` reads them.
	format_locale : LocaleInfo -> Format.LocaleInfo
}
```

```roc
# The app asks once at mount, and keeps what `Format` reads.
plan = |_| [System.locale_info().map_ok(System.format_locale)]

# Wherever a number is shown:
Format.currency(total, { locale })
```

`format_locale` scans the system's currency pattern, so an app calls it once, on the answer, and stores the `Format.LocaleInfo`. A job that formats takes the same value in its input. `format_locale` is a pure function in `System`, which imports `Format`. `Format` imports nothing of `System`, so the presets work in an app that never asks. This change adds no ask, no host code and no spec step: `System.locale_info`, its service request and the `(locale "de-DE")` setup step belong to "Answer clocks, regional settings and a machine identifier with `System`" (`workers/07`). Note that `Format.LocaleInfo.from_parts` validates invariants (`currency_decimals` clamped `0..9`, empty `decimal_separator` falling back to `"."`, `grouping` sizes in `1..9`) so arbitrary Foundation locale answers never trigger an unexpected failure or formatting loop.

## Host work

None. The host's part is in "Answer clocks, regional settings and a machine identifier with `System`".

## Modelling

Quint: no model. This is one pure function and the host keeps nothing for it.

roc-star: `tests/star/system/correctness.roc` gains one target. For any `System.LocaleInfo`, with any UTF-8 in the text fields (including quotes `'...'`, U+00A0, U+202F, empty strings, and malformed patterns), any `currency_decimals` (`0..255`), and any two group sizes (`0..255`), `format_locale` answers a valid `Format.LocaleInfo` and never crashes. Its `grouping` is `[]` when `primary == 0`, `[min(primary, 9)]` when `secondary == 0` or `secondary == primary`, and `[min(primary, 9), min(secondary, 9)]` otherwise. Its `currency_position` is `Before` or `BeforeSpaced` when unquoted `¤` comes before the first digit placeholder, and the spaced tags when space / NBSP / narrow NBSP lies between them. No performance workload: the function runs once at mount.

## Tests

- An `expect` with `##` doc comments in `System.roc` for each of the 8 locales `Format` has a preset for (`en_us`, `en_gb`, `en_au`, `en_in`, `de_de`, `fr_fr`, `ja_jp`, `iso`), plus edge-case `expect`s for quoted literals in currency patterns (`'USD' ¤#,##0.00`), empty separators, `currency_decimals > 9`, and `grouping_size == 0`.
- A spec of Checksum (`examples/checksum`) sets `(locale "de-DE")` and expects a file's size to read `1,2 MB`.
- A spec of Releases (`examples/releases`) sets `(locale "en-IN")` and expects a download count of `12,34,567`.

## Documentation

- `docs/services.adoc`, "The environment at launch" > "System settings" (reference): `System.format_locale`, pattern normalization, and fallback rules.
- `docs/controls.adoc`: a how-to, "Show numbers, sizes and times", written against Checksum (`[specs=…]`). It says which function suits which quantity and ends with asking for the user's conventions at mount and passing them to every call.
- `docs/search-config.tsv`: add `term` row for `System.format_locale`.
- Release note: "`System.format_locale` turns the user's regional settings into a locale `Format` reads."

## Examples

- Checksum (`examples/checksum`), which replaces `file-inspector`: file sizes and modification times, formatted with the user's conventions. The code shows the whole path in one place: the ask in the plan, the answer in the store, the locale passed to each call.
- Releases (`examples/releases`), which replaces `http-fetch`: asset sizes, download counts and the time a download took. Its comments say what a preset is for, a fixed format for a file another program reads, and when to use the user's.

## Decisions

- Keep `System.locale_info` sampled at mount rather than subscribing to live `NSLocale.currentLocaleDidChangeNotification` updates, keeping app state stable within a run.
- Retain `short_date_pattern` and `short_time_pattern` as raw fields on `System.LocaleInfo` without adding a custom pattern date formatter, leaving localized date formatting to `roc-time`.
- Omit list separators from `Format.LocaleInfo`, because CSV writing belongs to `roc-parser` (`roc-parser/package/CSV.roc:380-392`), which always uses a comma and needs no locale delimiter.

## Performance

- **What can grow:** Very little: two group sizes and one currency pattern. The number of formatted values must not change how often the conventions are asked for or converted.
- **Record:** The `de-DE` spec of Checksum and the `en-IN` spec of Releases. No roc-star growth workload, as the plan says.
- **Expected cost:** One ask at mount and no further request or wakeup afterwards. `format_locale` runs once for the answer, and a formatted value reads the stored `Format.LocaleInfo`. So a list of 100 values allocates for its values alone, which `expect-allocations-at-most` bounds in Checksum's spec.
- **Look for:** The pattern scanned per row or per turn. A new grouping list allocated for each value shown. A second ask when a view is shown again.
- **Queries:** `effects` for the one request, `allocations` for the turns that format.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `platform/System.roc` defines `format_locale : LocaleInfo -> Format.LocaleInfo`, parsing unquoted Unicode currency patterns (`¤`, ` `, U+00A0, U+202F), building `1..9`-bounded `grouping` lists, and clamping `currency_decimals` (`0..9`) without crashing on empty or malformed inputs.
- [ ] `System.roc` `expect`s (with `##` doc comments) verify all 8 `Format` presets and edge cases; `tests/star/system/correctness.roc` passes totality and grouping/position invariants over arbitrary UTF-8 and `U8` inputs.
- [ ] `examples/checksum` (`(locale "de-DE")` -> `1,2 MB`) and `examples/releases` (`(locale "en-IN")` -> `12,34,567`) specs pass; `docs/services.adoc`, `docs/controls.adoc`, `docs/search-config.tsv`, and release notes are updated; `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- Windows: `platform/System.roc` (`LocaleInfo`, `locale_info`), `platform/Format.roc:956` (the grouping string), `:386` (the currency code), `platform/FormsNumber.roc` (`from_locale_info`).
- https://developer.apple.com/documentation/foundation/locale
- https://developer.apple.com/documentation/foundation/numberformatter
