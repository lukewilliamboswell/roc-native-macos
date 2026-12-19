---
title: Record the platform's wire numbers in one chapter of the manual
area: foundation
kind: docs
size: S
depends_on: ["Take roc-signals engine 0.10.0 and own the platform's services", "Give the host's handle table a kind for each resource"]
needs_roc_signals_release: no
touches: [docs/wire-numbers.adoc, docs/architecture-services.adoc, docs/index.adoc, docs/extending.adoc, docs/architecture.adoc]
---

A contributor who adds a capability can look up which service kind, answer tag, handle kind and hosted-function prefix are free, and records the ones they take. Today the numbers are literals spread over the host: effect kinds in a `switch` (`host/Effects.swift:13-46`), answer tags where each answer is built (`host/Effects.swift:22`, `host/Files.swift:312`, `host/Workers.swift:1033`), the one handle kind in the table (`host/Files.swift:66`), and the expected declaration sections in one comparison (`host/Boot.swift:39`). Once the platform owns its services, every new capability takes numbers from these spaces, and two issues written at the same time can take the same one.

## Host work

The Swift host does not change. The work is one new chapter, `docs/wire-numbers.adoc`, after the Windows platform's allocations chapter (`roc-native-windows/docs/allocations.adoc`, 259 lines).

The chapter has one table per number space, each with the owner, the range and the meaning:

| Table | What it records | First contents |
|---|---|---|
| Hosted function names | The prefix each subsystem's hosted functions carry | `roc_task_` (seven functions, `platform/main.roc:40-46`) |
| Service kinds | The `U16` kind of each request and command | 1 to 4, 8, 11, 13, 14 and 17, the commands 102 to 106, and audio's kinds |
| Service answer tags | The `U16` tag of each answer | The tags the host sends today: 1, 3, 4, 5, 7, 10, 11, 13, 18, 19 and 26 |
| Handle kind numbers | The byte in bits 16 to 23 of a token | 1, a file or a builder |
| Fault classes | The byte of a `WorkLost` answer | 1 to 8 |
| Boot and declaration sections | Which section numbers the engine owns and which the platform attaches | Boot 1 to 11; declarations 13 and 14 are the engine's |

Three rules open the chapter, as they open the Windows one: check the table before you take a number, record what you take in the same pull request, and keep a retired number's meaning.

Where a subsystem exists on both platforms, the range is the Windows platform's, so a Roc module ported from it keeps its constants: audio's service kinds are 340 to 343 and its handle kind is 80 (`roc-native-windows/docs/allocations.adoc:79`, `:208`). Ranges are reserved now for the capabilities the roadmap names, so that their issues can cite a range before any code exists.

## Modelling

Quint: none. This issue adds no host state machine; it writes down numbers the host already uses.

roc-star: no suite. The chapter is prose and tables. The agreement between the chapter and the code is checked by review; see the open question for a mechanical check.

## Tests

No spec changes. `docs.yml` builds the new chapter with the rest of the manual, so a malformed table fails there.

## Documentation

- `docs/wire-numbers.adoc`, "Wire numbers", which is reference and holds tables only. `docs/index.adoc`'s opening paragraph links it beside the other chapters (lines 13-17 today).
- `docs/extending.adoc`, "Add a service" (how-to): a step that sends a contributor to the chapter before they pick a kind or a tag.
- `docs/architecture.adoc`, "Effects and threads", and `docs/architecture-services.adoc`, "Files", are explanation: they stop listing numbers inline and link to the tables.

The chapter is for contributors. An app author never sees these numbers, so the release notes need no line.

## Examples

No home among the nine apps and no fixture. No app shows a wire number.

## Open questions

- Should the gate check that the chapter and the code agree? I recommend not yet. It would need the kinds as named constants in one Swift file and one Roc module, which is worth doing when the host's service dispatch is reorganised; until then a reviewer checks the table in the pull request that takes a number.
- Should ranges be reserved now for every Windows subsystem, or only for those on this roadmap? I recommend only those on the roadmap, each with the Windows range, and leaving the rest marked unassigned.

## References

- `roc-native-windows/docs/allocations.adoc` (sections "Hosted function names", "Handle kind numbers", "Result and fault code bytes", "Service answer tags", "Service kinds", "Boot and declaration sections")
- `roc-native-windows/docs/index.adoc:28` and `roc-native-windows/docs/contributing.adoc:939` (how the chapter is linked and used)
- roc-signals `design.md` at tag `0.10.0`, Appendix B, for the engine's own numbers
