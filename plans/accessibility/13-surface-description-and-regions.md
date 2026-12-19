---
title: Describe a drawing surface and its regions to VoiceOver
area: accessibility
kind: feature
size: M
depends_on: [Read the accessibility tree in a spec with expect-accessible, Give Ui.image a description and stop reading symbol names to VoiceOver, Unit-test the Swift host in the check gate, Check pure Roc with roc-star correctness and performance suites]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/Drawing.swift, host/Accessibility.swift, host/Dump.swift, host/Spec.swift, host/interfaces.json, host/tests/RegionTests.swift (new), tests/star/ui, docs/ui.adoc, docs/architecture-media.adoc, docs/accessibility.adoc, examples/starter, cli/Bundle.roc, tests/apps/surface, tests/apps/audio, examples/business-dashboard]
---

An author can say what a picture shows as it changes, mark a surface that is only decoration, and let a VoiceOver user move through the parts of a chart and hear each one's value. Today a surface is one image element with a fixed name. `SurfaceProps.label` is a required `Str` (`platform/Ui.roc:951`), written once as an attribute (`platform/Ui.roc:973`), and the host sets it as the accessibility label of a view whose role is always image (`host/Drawing.swift:532-533`, `588-590`). So a chart of twelve bars is one image named "Plot" to VoiceOver, and the glow behind the level meter in `examples/player`, which becomes the fixture `tests/apps/audio`, is decoration that VoiceOver is given as an image named "Meter backlight", because the label cannot be left out (`examples/player/src/main.roc:171-177`).

## Proposed API

```roc
## What an informative graphic is called, and a longer account of what it
## shows now.
GraphicDescriptionProps(ctx) := {
	label : Signal(ctx, Str),
	details : Signal(ctx, [NoDetails, Details(Str)]) ?? Engine.const(NoDetails),
}

## A graphic VoiceOver reads, or one it skips.
GraphicDescription(ctx) := [Decorative, Described(GraphicDescriptionProps(ctx))]

## One part of a picture that VoiceOver can move to: its name, its value,
## and where it is, in the scene's own coordinates. `key` says which region
## it is from one scene to the next.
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

Ui.surface(
	bars.map(Chart.marks),
	{
		description: Described({ label: "Spending by category", details: total.map(|t| Details("Total ${t}")) }),
		regions: bars.map(|bs| bs.map(|b| { key: b.name, label: b.name, value: Value(b.amount), area: b.area })),
	},
)

Ui.surface(Engine.const([]), { description: Decorative, shader: Engine.const(glow) })
```

`description` replaces `label`, a breaking change. The type is Windows' `GraphicDescription` with the same two tags and fields (`roc-native-windows/platform/FluentLayout.roc:278-284`), kept because the need is the same. `Ui.image` uses the shorter `Description` from "Give Ui.image a description and stop reading symbol names to VoiceOver": its props are already a signal, and a surface's are not, so a surface's text carries its own signals.

`regions` is new and has no Windows counterpart in `Ui`; Windows gets a chart's parts from its scene renderer, which does not apply here. A region's `area` is in the units of `space` (`platform/Ui.roc:888`), so it scales with the picture.

## Host work

- `Described` writes the `label` attribute as today, now from a signal, and a `details` attribute that the host sets as accessibility help with `setAccessibilityHelp(_:)`. `Decorative` writes an empty `label`, and the surface calls `setAccessibilityElement(false)`, as an asset image does (`host/Assets.swift:137-140`).
- A `regions` attribute carries the list as text, one region a line, built in Roc as `scene_text` builds a scene (`platform/Ui.roc:982`). The host decodes it in `DrawingSurface.apply` (`host/Drawing.swift:544`).
- With regions, the surface's role becomes group, and each region is an `NSAccessibilityElement` child made with `element(withRole:frame:label:parent:)`, role image, with its value set by `setAccessibilityValue(_:)`. Its frame is the region's area mapped through the surface's space to the view, set with `setAccessibilityFrameInParentSpace(_:)`, and recomputed when the surface's size, its space or the list changes.
- Elements are kept by `key`. A region whose key is in both the old and the new list keeps its element, so a VoiceOver cursor resting on it stays there while its value changes. When the list changes, the host posts `NSAccessibility.Notification.layoutChanged` for the surface once, at the end of the batch.
- A surface takes at most 1,024 regions. More is a host error in one sentence that names the count and the limit. Two regions with one key are the same error class.
- Regions are read only. Nothing in them can be pressed; a part of a picture that acts needs a control, or the pointer work in "Deliver pointer events on a drawing surface" together with a keyboard route.

All on the main thread, in `applyAttr` and at the end of `apply`. Catalog: the class `NSAccessibilityElement` and the constants `NSAccessibilityGroupRole` and `NSAccessibilityLayoutChangedNotification` join AppKit's entry in `host/interfaces.json`, as does the function `NSAccessibilityPostNotification`, each with its documentation page as evidence. The build's audit names the exact set.

## Modelling

Quint: no model. A surface's children are a function of three inputs, the region list, the space and the view's bounds, recomputed whenever one changes, and the only thing kept between turns is which element a key has. Nothing answers later and nothing runs off the main thread. That function is covered by `host/tests/RegionTests.swift`, under "Unit-test the Swift host in the check gate": the three inputs set in every order within one batch give the same frames; a key present before and after keeps its element; a removed key's element is gone; 1,025 regions and a repeated key each end in the one sentence.

roc-star, under "Check pure Roc with roc-star correctness and performance suites":

- `tests/star/ui/correctness.roc` gains a target `region-text`. Its generator builds up to 64 regions whose keys, labels and values hold any bytes, tabs and line breaks among them. A decoder written in the suite reads the text back, and the target checks that the decoded list equals the input, that the text has one line for each region, and that two different lists never give the same text.
- `tests/star/ui/perf.roc` gains a workload encoding `n` regions, `n` from 64 to 1,024, with `max_growth: Linear`.

## Tests

A spec reads the real tree AppKit builds for the driven window; nothing is simulated.

- `tests/apps/surface`, the fixture made of the visualizer: a surface with three regions records an `expect-accessibility` tree of a group with three image children, each with its label and value. A spec changes one value and expects the child's `:value` changed, and another changes `details` and expects `:help` changed.
- `tests/apps/audio`, the fixture made of the player: its meter glow is `Decorative` and absent from the recorded tree.
- Harbourline (`examples/business-dashboard`): one plot's recorded tree lists a region for each bar, with the value its table shows.
- The `(surface "label")` locator matches a described surface by its label, as it does today (`host/Spec.swift:456-460`). A decorative surface has no label to be found by.
- `host/Dump.swift` prints `:regions N` for a surface that has them, so the recorded dumps that include one are re-recorded.

## Documentation

- `docs/ui.adoc`, reference: `SurfaceProps` in the props table (line 137), `GraphicDescription` and `Region` in the drawing section, the limit of 1,024, and that regions are read only.
- `docs/architecture-media.adoc`, explanation: "Drawing surfaces" (`docs/architecture.adoc:303-310` today) gains the `details` and `regions` attributes, the child elements and how their frames follow the space.
- `docs/accessibility.adoc`, how-to: a new section "Describe a picture", with three steps: say what the picture shows now, mark decoration, and give a chart's parts as regions in reading order.
- An author is told that regions are in the scene's coordinates, that `key` keeps VoiceOver's place across updates, and that a surface that animates should change its `details` at a pace a person can listen to, a few times a minute at most.
- Release notes: "`Ui.surface`'s `label` is now a required `description`, `Described({ label, details })` or `Decorative`. A surface takes `regions`, which VoiceOver reads as the parts of the picture."

## Examples

Harbourline (`examples/business-dashboard`) is the home for `regions`: it is the one app whose pictures carry quantities a user reads. Each plot is `Described` by its title, with its summary as `details`, and gives its bars or points as regions with the values its table shows, so a VoiceOver user steps through a quarter's figures on the picture itself. The regions are built from the same rows as the table in one short, commented function, which is the code a reader learns from: a region's label and value are the words a person would say for that bar. Harbourline's plots are drawn through `Viz.view`, and "Show a Viz.Plan on a surface with Viz.view" leaves open how it takes this description. Where a plot's marks can be pressed, "Reach a surface's pickable marks from the keyboard and VoiceOver" gives each mark a region of its own, and the app's list keeps what is not a mark.

Harbourline is added by "Add Harbourline, the one example that reads data from plots, maps and tables", which names this issue among those it uses. This issue does not wait for it: whichever lands second makes the change.

Music (`examples/starter`) gets a description only: its visual is described by the preset's name, with the track that is playing as `details`, where it has the fixed label "Visualizer" today (`examples/starter/src/Visual.roc:42-47`). It has no regions, because nothing in the picture is a value. `cli/Bundle.roc` is regenerated.

The decorative case has no home in an app. It is in the fixture `tests/apps/audio`, and the contrived region cases are in `tests/apps/surface`.

## Open questions

- Is 1,024 regions the right limit? A scatter plot can have more points than a person would step through. I recommend 1,024 and a sentence in the manual telling an author to give a dense plot's summary in `details` and its clusters as regions.
- Should a chart also offer Apple's audio graph (`AXChart` in the Accessibility framework)? It is a new framework for the catalog and a second description of the same data. I recommend leaving it until a charting module exists to produce it.
- Should a region take a role, so a bar reads as a level indicator? I recommend image for all regions now, and a `role` field when the audit shows a case image reads badly for.

## References

- `roc-native-windows/platform/FluentLayout.roc` (`GraphicDescription`, `GraphicDescriptionProps`), `roc-native-windows/platform/Ui.roc:2332-2338`, `roc-native-windows/docs/accessibility.adoc` ("Labels, graphics, and announcements").
- https://developer.apple.com/documentation/appkit/nsaccessibilityelement-swift.class
- https://developer.apple.com/documentation/appkit/nsaccessibilityelement-swift.class/element(withrole:frame:label:parent:)
- https://developer.apple.com/documentation/appkit/nsaccessibilityelement-swift.class/accessibilityframeinparentspace
- https://developer.apple.com/documentation/appkit/nsaccessibilityprotocol/setaccessibilityhelp(_:)
- https://developer.apple.com/documentation/appkit/nsaccessibilityprotocol/setaccessibilityvalue(_:)
- https://developer.apple.com/documentation/appkit/nsaccessibility-swift.struct/notification/layoutchanged
