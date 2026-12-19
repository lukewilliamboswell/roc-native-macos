---
title: Report the user's number and currency conventions to Format
area: pure-roc
kind: feature
size: S
depends_on: ["Port Format with its locale presets", "Answer clocks, regional settings and a machine identifier with `System`", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/System.roc, platform/test.roc, tests/star/system, docs/controls.adoc, docs/ui.adoc, examples/checksum, examples/releases]
---

An app can format numbers and money the way the user set in System Settings, Language & Region, where a German user sees `1.234,50 €` and an Indian user `12,34,567`. "Port Format with its locale presets" formats in a locale the author names. The user's own conventions come from the host, which "Answer clocks, regional settings and a machine identifier with `System`" answers as `System.LocaleInfo`. This issue turns that answer into a `Format.LocaleInfo`. Today the host's boot facts carry the preferred languages and the time zone and no number conventions (`host/Boot.swift:165-211`).

The host reports facts: two group sizes, the separators and the currency pattern in Unicode number-pattern syntax. Two decisions are made in Roc, once, so nothing parses a pattern while it formats:

- the list of group sizes from the primary and secondary size (`en-IN` reports 3 and 2 and groups as `12,34,567`);
- the currency's position, from where `¤` sits in the pattern and whether a space separates it.

## Proposed API

```roc
System := [].{
	## The user's conventions as `Format` reads them.
	format_locale : LocaleInfo -> Format.LocaleInfo
}
```

```roc
# The app asks once at mount and keeps the answer in state.
plan = |_| [System.locale_info({})]

# Wherever a number is shown:
Format.currency(total, { locale: System.format_locale(info) })
```

`format_locale` is a pure function in `System`, which imports `Format`. `Format` imports nothing of `System`, so the presets work in an app that never asks. This issue adds no ask, no host code and no spec step: `System.locale_info`, its service request and the `(locale "de-DE")` setup step belong to the `System` issue.

## Host work

None. The host's part is in "Answer clocks, regional settings and a machine identifier with `System`".

## Modelling

Quint: no model. This is one pure function and the host keeps nothing for it.

roc-star: `tests/star/system/correctness.roc` gains one target. For any `System.LocaleInfo`, with any UTF-8 in the text fields and any two group sizes, `format_locale` answers and never crashes. Its `grouping` is `[primary]` when the secondary size is zero or equal and `[primary, secondary]` otherwise. Its `currency_position` is `Before` or `BeforeSpaced` exactly when `¤` comes before the first digit placeholder, and the spaced tags exactly when a space or a no-break space lies between the two. No performance workload: the function runs once at mount.

## Tests

- An `expect` in `System.roc` for each locale `Format` has a preset for: the facts Foundation reports for that locale give the preset. The facts are written out in the test, read from the spec host's answer for `(locale …)`, so a preset that drifts from Foundation fails here.
- A spec of Checksum (`examples/checksum`) sets `(locale "de-DE")` and expects a file's size to read `1,2 MB`.
- A spec of Releases (`examples/releases`) sets `(locale "en-IN")` and expects a download count of `12,34,567`.

## Documentation

- `docs/ui.adoc`, the section the `System` issue adds for `System` (reference): `format_locale`.
- `docs/controls.adoc`: a how-to, "Show numbers, sizes and times", written against Checksum. It says which function suits which quantity and ends with asking for the user's conventions at mount and passing them to every call.
- Release note: "`System.format_locale` turns the user's regional settings into a locale `Format` reads."

## Examples

- Checksum (`examples/checksum`), which replaces `file-inspector`: file sizes and modification times, formatted with the user's conventions. The code shows the whole path in one place: the ask in the plan, the answer in the store, the locale passed to each call.
- Releases (`examples/releases`), which replaces `http-fetch`: asset sizes, download counts and the time a download took. Its comments say what a preset is for, a fixed format for a file another program reads, and when to use the user's.

## Open questions

- Should the answer follow a change in System Settings while the app runs? Foundation posts `NSLocale.currentLocaleDidChangeNotification`. Recommendation: leave it to the `System` issue. An app that asks at mount is right at every launch.
- `System.LocaleInfo` carries `short_date_pattern` and `short_time_pattern`, and no function reads them yet. Formatting a date in the user's pattern is roc-time's to add; its one display profile today is English (`roc-time/package/EnglishGregorian.roc`). Recommendation: keep the two facts in `System.LocaleInfo` and write no date formatter here.
- Should `Format.LocaleInfo` carry the user's list separator? Windows used it as the CSV delimiter. Recommendation: no. CSV is roc-parser's, whose writer always uses a comma (`roc-parser/package/CSV.roc:380-392`), and a delimiter choice belongs there.

## References

- Windows: `platform/System.roc` (`LocaleInfo`, `locale_info`), `platform/Format.roc:956` (the grouping string), `:386` (the currency code), `platform/FormsNumber.roc` (`from_locale_info`).
- https://developer.apple.com/documentation/foundation/locale
- https://developer.apple.com/documentation/foundation/numberformatter
