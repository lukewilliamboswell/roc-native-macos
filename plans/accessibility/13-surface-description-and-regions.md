---
title: Describe a drawing surface and its regions to VoiceOver
area: accessibility
kind: feature
size: M
depends_on: [Read the accessibility tree in a spec with expect-accessible, Give Ui.image a description and stop reading symbol names to VoiceOver, Unit-test the Swift host in the check gate, Check pure Roc with roc-star correctness and performance suites]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/drawing/Drawing.swift, host/driver/Accessibility.swift, host/driver/Dump.swift, host/driver/Spec.swift, host/interfaces.json, host/tests/RegionTests.swift (new), tests/star/ui, docs/ui.adoc, docs/architecture-media.adoc, docs/accessibility.adoc, docs/search-config.tsv, examples/starter, cli/Bundle.roc, tests/apps/surface, tests/apps/audio, examples/business-dashboard]
---

An author can say what a picture shows as it changes, mark a surface as decoration, and let a VoiceOver user move through the parts of a chart and hear each one's value. Today a surface is one image element with a fixed name (`SurfaceProps.label` in `platform/Ui.roc`, `DrawingSurface` in `host/drawing/Drawing.swift`). So a twelve-bar chart reads as a single image named `"Plot"`, and the glow behind the level meter in `tests/apps/audio` cannot be omitted from the accessibility tree because `label` is required.

## Proposed API

```roc
## What an informative graphic is called, and a longer account of what it
## shows now.
GraphicDescriptionProps(ctx) := {
	label : Signal(ctx, Str),
	details : Signal(ctx, [NoDetails, Details(Str)]) ?? Engine.const(NoDetails),
}

## A graphic VoiceOver reads, or one it skips.
GraphicDescription(ctx) : [Decorative, Described(GraphicDescriptionProps(ctx))]

## One part of a picture that VoiceOver can move to: its name, its value,
## and where it is, in the scene's own coordinates. `key` identifies the
## region across scene updates.
Region : {
	key : Str,
	label : Str,
	value : [NoValue, Value(Str)],
	area : Area,
}

SurfaceProps(ctx) := {
	description : GraphicDescription(ctx),
	regions : Signal(ctx, List(Region)) ?? Engine.const([]),
	space : Signal(ctx, Space) ?? Engine.const(Points),
	# … as today
}

regions_text : List(Region) -> Str

Ui.surface(
	bars.map(Chart.marks),
	{
		description: Described({ label: "Spending by category", details: total.map(|t| Details("Total ${t}")) }),
		regions: bars.map(|bs| bs.map(|b| { key: b.name, label: b.name, value: Value(b.amount), area: b.area })),
	},
)

Ui.surface(Engine.const([]), { description: Decorative, shader: Engine.const(glow) })
```

`description` replaces `label`, a breaking change. The type matches Windows' `GraphicDescription` (`roc-native-windows/platform/FluentLayout.roc:278-284`). `Ui.image` uses the shorter `Description` (`accessibility/04`) because its props are already a signal, whereas a surface's text needs its own signals.

`regions` is new and has no Windows counterpart in `Ui`. A region's `area` is in the units of `space` (`platform/Ui.roc`), so it scales with the picture.

## Host work

- `Described` writes the `label` attribute as today (from a signal) and a `details` attribute set with `setAccessibilityHelp(_:)` (clearing to `nil` when `NoDetails`). `Decorative` writes an empty `label`, sets `setAccessibilityElement(false)`, and clears accessibility children (`setAccessibilityChildren(nil)`), matching `Picture` (`host/elements/Assets.swift`); declaring non-empty `regions` on a `Decorative` surface is a `fatal` host error (`"decorative surface cannot declare regions"`).
- `regions_text` encodes `regions` one per line (escaping tabs, newlines, and backslashes), and `DrawingSurface.apply` (`host/drawing/Drawing.swift`) decodes and validates every region before building accessibility elements.
  A surface accepts at most `1,024` explicit regions; `> 1,024` calls `fatal("surface has \(count) regions, at most 1024 are supported")`, and an empty `key` or duplicate `key` calls `fatal`. (When `pure-roc/08` later appends auto-generated pick-group regions, explicit regions plus pick groups share the 1,024 budget, and exceeding 1,024 from auto-generated pick groups falls back to one image rather than crashing.)
  Any region with non-finite (`NaN`/`Inf`) `x`, `y`, `width`, or `height`, or negative `width` or `height`, calls `fatal("region \(key) has invalid area (\(x), \(y), \(w), \(h))")`, while zero-width or zero-height areas (`>= 0`) are permitted.
- With non-empty regions, the surface's role becomes `.group` (`NSAccessibilityGroupRole`), and each region is an `NSAccessibilityElement` child made with `element(withRole: .image, frame: ..., label: ..., parent: self)` and `setAccessibilityValue(_:)` (or `nil` for `NoValue`). Its area maps through `space` (`Points` or `Fit`) into `DrawingSurface` coordinates; because `DrawingSurface.isFlipped` is `true`, `accessibilityFrameInParentSpace` and `accessibilityFrame` are computed and verified against real screen/window bounds in `RegionTests.swift` whenever size, `space`, or `regions` change.
- Elements are retained by `key`: when `key` persists across batches, its `NSAccessibilityElement` is reused so VoiceOver's cursor stays on it while its value updates. Value-only updates modify `setAccessibilityValue(_:)` without posting `layoutChanged`; structural, order, label, or area changes post `NSAccessibility.post(element: self, notification: .layoutChanged)` once at batch end when `self.window != nil`.
- Regions are read-only. Interactive parts use controls or `pure-roc/08` pick groups.

All runs on `@MainActor` in `applyAttr` and batch end. Catalog (`host/interfaces.json`, per `host/PROVENANCE.md`): `_OBJC_CLASS_$_NSAccessibilityElement`, `_NSAccessibilityGroupRole`, `_NSAccessibilityLayoutChangedNotification`, and `_NSAccessibilityPostNotification` join AppKit's entry with Apple developer documentation pages as evidence (plus any Swift overlay helper symbols reported by `nm -u`).

## Modelling

Quint: none. A surface's region elements are a deterministic function of `regions`, `space`, and view bounds with `key`-based element reuse, running wholly on `@MainActor`. `host/tests/RegionTests.swift` tests: attribute arrival in every order within one batch gives identical frames; existing `key` reuses its `NSAccessibilityElement` and value-only changes skip `layoutChanged`; removed `key` drops its element; `Fit` and `Points` frame geometry (including `isFlipped` verification against `accessibilityFrame`); `1,025` regions, duplicate `key`, empty `key`, `Decorative` + non-empty `regions`, negative `width`/`height`, and `NaN`/`Inf` coordinates each fail in child-process `fatal` checks.

roc-star, under `tests/star/ui/`:

- `tests/star/ui/correctness.roc` (`region-text`): generates up to 64 regions whose keys, labels, and values contain arbitrary UTF-8, tabs, backslashes, and line breaks; decodes `regions_text` back and asserts exact round-trip, line count == region count, and injectivity.
- `tests/star/ui/perf.roc`: encodes `n` regions (`n` from 64 to 1,024) with `max_growth: Linear`.
- `platform/Ui.roc` includes `##`-documented `expect`s for `regions_text` (including escaping and `NoValue` vs `Value`).

## Tests

A spec reads the real AppKit tree for the driven window.

- `tests/apps/surface`: three regions record an `expect-accessibility` tree of a group with three image children; updating a value updates `:value`; updating `details` updates `:help`.
- `tests/apps/audio`: its meter glow is `Decorative` and omitted from `expect-accessibility`.
- Harbourline (`examples/business-dashboard`): one plot's recorded tree lists a region per bar matching its table values.
- `(surface "label")` matches a described surface (`host/driver/Spec.swift`).
- `host/driver/Dump.swift` prints `:regions N` for surfaces with regions; affected dumps are re-recorded.

## Documentation

- `docs/ui.adoc` (reference): update `SurfaceProps` in the Props table, document `GraphicDescription`, `GraphicDescriptionProps`, `Region`, the 1,024 limit, and read-only semantics in `[#drawing]`; add them to `docs/search-config.tsv`.
- `docs/architecture-media.adoc` (explanation, `[#drawing-surfaces]`): document `details` and `regions` attributes, `NSAccessibilityElement` child reuse, `space` frame mapping, and `layoutChanged`.
- `docs/accessibility.adoc` (how-to): add `[#describe-a-picture]` covering live `details`, `Decorative`, and ordered `regions` (with guidance to summarize dense >1,024-point plots in `details` and cluster `regions`).
- Release notes: "`Ui.surface`'s `label` is now a required `description`, `Described({ label, details })` or `Decorative`. A surface takes `regions`, which VoiceOver reads as the parts of the picture."

## Examples

Harbourline (`examples/business-dashboard`) builds plot `regions` from the same rows as its tables in a commented helper function (`Viz.view` in `pure-roc/14` passes plan title/description, and `pure-roc/08` covers interactive pick groups). Music (`examples/starter`) describes its visual by preset name with playing track in `details`, regenerating `cli/Bundle.roc`.

## Decisions

- **Enforce 1,024 explicit regions with `fatal` and document clustering**: More than 1,024 regions exceeds what a screen-reader user can navigate; dense plots summarize in `details` and expose clustered regions.
- **Defer `AXChart` (`Accessibility` framework)**: Adding a second framework and chart-descriptor schema waits until charting modules (`pure-roc/14`–`16`) are established.
- **Use `.image` role for all explicit regions**: Interactive buttons belong to `Ui` controls or `pure-roc/08` pick groups; read-only chart parts keep `.image` until the VoiceOver audit identifies a case needing a distinct role.

## Acceptance Criteria

- [ ] `platform/Ui.roc` replaces `SurfaceProps.label` with `description : GraphicDescription(ctx)`, adds `regions : Signal(ctx, List(Region))`, and defines `regions_text` with `##`-documented `expect`s.
- [ ] `host/drawing/Drawing.swift` and `host/driver/Dump.swift` handle `Described`/`Decorative`/`details`/`regions`, reuse `NSAccessibilityElement`s by `key`, map `Area` through `space` accurately on flipped views, post `layoutChanged` on structural changes only, and `fatal` on `> 1,024` regions, duplicate/empty keys, `Decorative` + regions, or invalid/non-finite `Area`s.
- [ ] `host/interfaces.json` records `_OBJC_CLASS_$_NSAccessibilityElement`, `_NSAccessibilityGroupRole`, `_NSAccessibilityLayoutChangedNotification`, and `_NSAccessibilityPostNotification` with Apple docs evidence per `host/PROVENANCE.md`, and `blueprint run build -- host` passes symbol audit.
- [ ] `host/tests/RegionTests.swift` passes all layout, key-reuse, and `fatal` edge cases in plain, ASan, and TSan builds; `tests/star/ui/{correctness,perf}.roc` (`region-text`, `Linear` up to 1,024) pass via `macos.roc star`.
- [ ] `tests/apps/surface`, `tests/apps/audio`, `examples/starter` (`cli/Bundle.roc` regenerated), `examples/business-dashboard`, `docs/{ui,architecture-media,accessibility}.adoc`, `docs/search-config.tsv`, and `blueprint run check` pass.

## References

- `roc-native-windows/platform/FluentLayout.roc` (`GraphicDescription`, `GraphicDescriptionProps`), `roc-native-windows/platform/Ui.roc:2332-2338`, `roc-native-windows/docs/accessibility.adoc` ("Labels, graphics, and announcements").
- https://developer.apple.com/documentation/appkit/nsaccessibilityelement-swift.class
- https://developer.apple.com/documentation/appkit/nsaccessibilityelement-swift.class/element(withrole:frame:label:parent:)
- https://developer.apple.com/documentation/appkit/nsaccessibilityelement-swift.class/accessibilityframeinparentspace
- https://developer.apple.com/documentation/appkit/nsaccessibilityprotocol/setaccessibilityhelp(_:)
- https://developer.apple.com/documentation/appkit/nsaccessibilityprotocol/setaccessibilityvalue(_:)
- https://developer.apple.com/documentation/appkit/nsaccessibility-swift.struct/notification/layoutchanged
