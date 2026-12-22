---
title: Answer clocks, regional settings and a machine identifier with `System`
area: workers
kind: feature
size: M
depends_on: ["Take roc-signals engine 0.10.0 and own the platform's services", "Give a job its clocks and random bytes, pinned in specs", "Name packages in the platform and document how an app uses one", "Check pure Roc with roc-star correctness and performance suites", "Check host state machines with Quint models in the gate"]
needs_roc_signals_release: no
touches: [platform/System.roc, platform/main.roc, host/effects/SystemService.swift (new), host/effects/Effects.swift, host/driver/Spec.swift, host/driver/Simulated.swift, host/app/Boot.swift, host/interfaces.json, models/machine_identity.qnt (new), host/tests/MachineIdentityModelTests.swift (new), tests/star/system/, cli/Spec.roc, scripts/src/Spec.roc, examples/releases/, tests/apps/system/, docs/services.adoc, docs/specs.adoc, docs/architecture.adoc, docs/wire-numbers.adoc]
---

Once this lands the page can ask for an elapsed-time mark, the user's
formatting conventions, formatted dates, random bytes and a stable machine
identifier. Today the page learns about the machine once, at boot: the
time, a 16-byte seed, the preferred languages and the zone's offsets
(`host/app/Boot.swift`). It cannot format a date the way the user's
settings say, and it has no identifier to bind a licence to.

Each fact is a one-shot service request (`SERVICE_FX` + `EngineHost.service_ask`
from engine 0.10.0), so this follows the upgrade.

## Proposed API

```roc
System := [].{
	## A mark on the same scale as a job's `mark_time!`.
	monotonic : () -> Engine.Ask(Mark, [Refused])

	## The user's format locale as a BCP 47 tag (`"en-AU"`) and the time
	## zone's IANA identifier (`"Australia/Sydney"`).
	RegionalSettings : { format_locale : Str, zone : Str }
	regional_settings : () -> Engine.Ask(RegionalSettings, [Refused])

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
	locale_info : () -> Engine.Ask(LocaleInfo, [Refused])

	FormattedTime : { date : Str, time : Str }
	TimestampProps := { zone : [Local, Utc] ?? Local, date : [ShortDate, LongDate] ?? ShortDate }

	## Format up to 64 instants, in milliseconds since 1970. An empty
	## list answers `[]`; over 64 answers `TooLarge`.
	format_timestamps : List(I64), TimestampProps -> Engine.Ask(List(FormattedTime), [TooLarge, Refused])

	## Up to 65,536 fresh random bytes (`0` answers `[]`).
	secure_random : U64 -> Engine.Ask(List(U8), [TooLarge, Refused])

	## 64 lowercase hex digits: the SHA-256 of this Mac's hardware UUID
	## (salted with the app's bundle identifier when packaged). The host
	## reads it once, off the main thread, and keeps the answer.
	machine_id : () -> Engine.Ask(Str, [Unavailable, Refused])
}

saved_label : I64 -> Engine.Ask(List(System.FormattedTime), [TooLarge, Refused])
saved_label = |saved_ms| System.format_timestamps([saved_ms], { date: LongDate })
```

The names are Windows'. The shapes differ where the systems do:

- Zero-argument asks use `() -> ...` per the Roc Style Guide (`gist1.md`).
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
  Foundation answers the others without waiting, so they are answered in
  the turn that asks. `gethostuuid` can wait, so `machine_id` is read on a
  queue of the host's.
- `measure_labels!` is not ported: it measures text for the Windows scene.

## Host work

A new `host/effects/SystemService.swift` (`@MainActor` `ServiceHandler`,
registered in `ServiceTable` with `Authority.free`) serves six `SERVICE_FX`
kinds inside the `350..399` system/workers/network range reserved in
`docs/wire-numbers.adoc` (`350` monotonic, `351` regional, `352` locale
info, `353` format timestamps, `354` secure random, `355` machine id;
replacing Windows' `21, 42..44, 61..62` numbers which are unreserved on
macOS while keeping identical operand/answer byte layouts). The first five
answer on `@MainActor` via `Host.answer(..., last: true)` in the turn that
asked, and `machine_id` answers from a queue:

- `monotonic` (`350`): `clock_gettime(CLOCK_MONOTONIC)` less the host's
  boot start value (`host/app/Boot.swift`) shared with a job's `mark_time!`.
- `regional_settings` (`351`): `Locale.current.identifier(.bcp47)` and
  `TimeZone.current.identifier`.
- `locale_info` (`352`): `Locale.current` for separators and currency;
  `NumberFormatter` (`.decimal` and `.currency`) for `groupingSize`,
  `secondaryGroupingSize`, `minusSign`, `percentSymbol`,
  `maximumFractionDigits`, `positiveFormat` and `negativeFormat`;
  `DateFormatter` (`.short`) for date/time patterns;
  `Calendar.current.firstWeekday` mapped to `GregorianDate.Weekday`.
- `format_timestamps` (`353`): `format_timestamps([], ...)` returns `[]`;
  `> 64` instants is refused before calling the host (`TooLarge`);
  pre-1970 negative `I64` timestamps format cleanly via `Date(timeIntervalSince1970:)`.
- `secure_random` (`354`): `0` returns `[]`; `> 65_536` is refused before
  calling the host (`TooLarge`); otherwise `arc4random_buf`.
- `machine_id` (`355`): the first ask starts one read on a serial queue of
  the host's. Asks made meanwhile wait for the same read, and
  `MainActorHop.post` brings its answer to all of them. The host keeps the
  answer until the app quits, so a later ask is answered in its own turn.
  A failure isn't kept, and the next ask reads again. A cancelled ask gets
  no answer, and the read goes on for the others. The read is
  `gethostuuid` with a `1 s` timeout, salted with
  `Bundle.main.bundleIdentifier` (UTF-8) when present so two apps on one
  Mac cannot correlate users, hashed with `CC_SHA256` (already linked). A
  failed call or all-zero UUID answers `Unavailable`.

Catalog: `_gethostuuid` joins `libSystem` (`gethostuuid(2)` in Apple's
open-source `Libc`). `OBJC_CLASS_$_NSDateFormatter`,
`OBJC_CLASS_$_NSNumberFormatter` and `OBJC_CLASS_$_NSCalendar` join
`Foundation`, with whichever `libswiftFoundation` symbols the build's
audit names for `Locale`, `Calendar` and the formatters. No library is
new.

No grant: these are facts about the user's own machine, as on Windows.

In a spec (`host/driver/Spec.swift` / `Simulated.swift`), nothing comes
from the machine. `monotonic` reads the virtual clock. Regional asks
answer `en-US` and `UTC` unless setup says `(locale "en-AU")` or
`(time-zone "Australia/Sydney")` (failing one-sentence on invalid
identifiers in `Spec.roc`). `secure_random` draws from a fixed
SplitMix64 generator. `machine_id` answers `Unavailable` unless setup says
`(machine-id "...")`. Only the read itself is replaced, so a spec's ask
still crosses from the queue to the main actor (`cli/Spec.roc` copied to `scripts/src/Spec.roc`).

## Modelling

Quint. Five of the asks are answered inside the turn that made them, so
nothing interleaves with them. The machine identifier crosses a thread, and
`models/machine_identity.qnt` covers `MachineIdentity`, the value type in
`SystemService.swift` that holds its state.

- State: the read (`Idle`, `Reading` or `Posted` with its result), the kept
  answer, the asks that wait, and the answers sent.
- Actions: `ask(id)`, `cancel(id)`, `readPosted(result)`, `readDelivered`
  and `teardown`.
- Invariants: at most one read runs. No read starts once an answer is kept.
  Each ask is answered once at most, and never after its cancel or the
  teardown. Asks wait only while a read is on its way.
- Witnesses: `secondAskJoinsTest`, `cancelWhilePostedTest`,
  `failureThenAskReadsAgainTest` and `readEndsAfterTeardownTest`, whose
  answer is kept for the next page.

`host/tests/MachineIdentityModelTests.swift` replays the generated traces,
restates the witnesses, and runs a seeded walk with the read on a real
queue, under ThreadSanitizer too.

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
`Unavailable` without it; three `machine_id` asks in one turn, one of them
cancelled, give two answers and one read; 65 instants answer `TooLarge`; two `monotonic`
asks either side of `(advance-time 250)` differ by 250.

## Documentation

- `docs/services.adoc`, "System" (reference): each ask (`() ->` signatures),
  bounds (`0..64` instants, `0..65_536` bytes), `LocaleInfo` fields,
  and how `machine_id` is derived (hardware UUID + bundle ID, with advice
  not to log or transmit it unless required).
- `docs/specs.adoc`, "Setup" (reference): `(locale ...)`,
  `(time-zone ...)` and `(machine-id ...)`, and default values.
- `docs/architecture.adoc`, "Effects and threads" (explanation):
  `SystemService` (`Authority.free`) answers in the turn, except for the
  machine identifier, which is read once on a queue and kept.
- `docs/wire-numbers.adoc` (reference): `SERVICE_FX` `350..355` and their
  answer layouts.
- Release notes: "`System` answers a monotonic mark, regional settings,
  formatted timestamps, random bytes and a machine identifier."

## Examples

Releases (`examples/releases/`) shows each release's published time in the
user's own date and time format and its download counts with the user's
grouping separator. That needs `locale_info` once at boot and
`format_timestamps` for the visible rows, and the code that asks carries a
comment on why the answer is kept in state. One of its specs runs the same
list under `(locale "de-DE")`. `machine_id`, `secure_random` and
`monotonic` are covered by `tests/apps/system/`.

`tests/apps/system/` is the shared fixture for system, telemetry, serial,
and HID screens (created by whichever of those issues lands first).

## Decisions

- **Salt `machine_id` with the app's bundle identifier when present**:
  Hash the hardware UUID together with `Bundle.main.bundleIdentifier`
  (falling back to the hardware UUID alone when running outside a
  bundle), so two apps on one Mac cannot correlate users without opting in.
- **Use `gethostuuid` rather than IOKit's `IOPlatformUUID`**: `gethostuuid`
  adds a single `libSystem` entry with `Libc` man-page provenance instead
  of pulling IOKit into the catalog prematurely.

## Performance

- **What can grow:** Asks a turn, instants formatted (up to 64), random bytes and visible rows. The cost must not grow with the rows the app holds but does not show.
- **Record:** The specs of `tests/apps/system`, a capture of Releases under `(locale "de-DE")`, the roc-star suite `tests/star/system/perf.roc`, and a scenario in `bench/app` formatting the visible rows of a list of 100, 1,000 and 10,000.
- **Expected cost:** One request and one answer turn for each ask. `locale_info` once a launch and one `format_timestamps` for the rows that came into view, never one a row. No timer and no wakeups. `gethostuuid` can wait up to 1 s. It runs once in a launch, on a queue, and an ask after that is answered from memory.
- **Look for:** A formatter built anew for every ask. The same instants formatted again on an unrelated update. A wait for the machine identifier on the main thread.
- **Queries:** `growth`, `turns`, `effects`, `syncs`, `allocations` and `slow_ticks`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `System` exposes `monotonic`, `regional_settings`, `locale_info`, `machine_id` (using `() ->` signatures), `format_timestamps`, and `secure_random` in `platform/System.roc`, handling empty inputs (`[]`, `0`), pre-1970 timestamps, and `> 64` / `> 65_536` `TooLarge` bounds.
- [ ] `host/effects/SystemService.swift` (`Authority.free` on `SERVICE_FX` `350..355` in `docs/wire-numbers.adoc`) answers five of the asks in the turn, reads `gethostuuid` once off the main thread, keeps its hash with the bundle identifier for `machine_id`, and obeys `(locale ...)`, `(time-zone ...)`, and `(machine-id ...)` in specs (`cli/Spec.roc` copied to `scripts/src/Spec.roc`).
- [ ] `host/interfaces.json` adds `_gethostuuid` (`libSystem`, `gethostuuid(2)` evidence) and `NSDateFormatter`/`NSNumberFormatter`/`NSCalendar`/`Locale` entries with admissible open-source evidence.
- [ ] `models/machine_identity.qnt` with its invariants and witnesses, and `host/tests/MachineIdentityModelTests.swift` under plain, ASan and TSan, pass.
- [ ] `tests/star/system/{correctness,perf}.roc` (`max_growth: Linear`), `tests/apps/system/` specs, `examples/releases/` `(locale "de-DE")` spec, `docs/`, `blueprint run check`, and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- roc-native-windows `platform/System.roc`; `docs/apps.adoc`, "Read time
  and regional settings"; `docs/spec-runner.adoc` (`machine-id`).
- `gethostuuid(2)`:
  https://opensource.apple.com/source/Libc/Libc-583/man/gethostuuid.2.auto.html
- https://developer.apple.com/documentation/foundation/locale
- https://developer.apple.com/documentation/foundation/numberformatter
- https://developer.apple.com/documentation/foundation/dateformatter
- https://developer.apple.com/documentation/foundation/timezone
