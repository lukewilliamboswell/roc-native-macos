---
title: Port GeoMap on Canvas
area: pure-roc
kind: feature
size: L
depends_on: ["Add Canvas for layered, zoomable, pickable drawings in world coordinates", "Port the Viz plan model, ChartCore and SVG export", "Port Radix, FixedPoint, Evidence, Reports, MarkIds and Geometry", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/GeoMap.roc, platform/Viz.roc, platform/main.roc, platform/test.roc, tests/star/geomap, docs/data.adoc, bench/atlas, docs/visualize.adoc, examples/business-dashboard, tests/apps/viz]
---

An app can show a thematic map: regions shaded by a classified value, symbols sized by a quantity, flows between places, coverage zones and place labels, on a map the user pans, zooms and selects from. The module also checks a palette for contrast and colour-vision deficiency before the map ships. Today nothing in the platform draws a map. `GeoMap` is a copy of the Windows platform's module, 2,785 lines over `Canvas` there (`platform/GeoMap.roc`), and sharing it between the two platforms is later work. Its classification, palette and flow geometry (`:364-774` there) are pure and come as they are; its layers and controls are written against the macOS `Canvas` and AppKit.

## Proposed API

```roc
GeoMap := [].{
	MapLayer(ctx) : [
		BaseOutline(OutlineProps(ctx)),
		Choropleth(ChoroplethProps(ctx)),
		ProportionalSymbols(SymbolProps(ctx)),
		FlowLines(FlowProps(ctx)),
		Coverage(CoverageProps(ctx)),
		SelectionHighlight(HighlightProps(ctx)),
		Labels(LabelProps(ctx)),
		CustomLayer(Canvas.Layer(ctx)),
	]

	map : MapProps(ctx) -> Elem(ctx)

	ClassifyMode : [EqualInterval(U8), Quantile(U8), NaturalBreaks(U8), CustomBreaks(List(F64)), Categorical]
	classify : List(Try(F64, [Missing, Insufficient])), ClassifyMode, PaletteSpec -> Classification

	palette_colors : PaletteSpec -> List(Rgb)
	contrast_ratio : Rgb, Rgb -> F64
	simulate_cvd : CvdKind, Rgb -> Rgb
	audit_palette : List(Rgb), Rgb, F64 -> PaletteAudit

	proportional_diameters : List(F64), F32, F32 -> List(F32)
	build_flow_arcs : List(FlowRecord), FlowArcConfig -> FlowGeometry
}
```

```roc
GeoMap.map({
	label: "Sales by state",
	geometry: states,
	viewport,
	on_viewport: set_viewport,
	layers: [BaseOutline({}), Choropleth({ values: sales, mode: Quantile(5), palette: Sequential(Blues) }), Labels({ names })],
})
```

Layer names, `classify` and the palette functions are Windows' (`platform/GeoMap.roc:138-998` there, `docs/guide-graphics-charts-maps.adoc` "Accessible thematic maps with `GeoMap`"). What changes:

- `RasterUnderlay` is not ported. It needs image marks in a scene, which wait for "Show an image from a file handle or from the app's own pixels".
- Colours are `Rgb` records and `Viz.Ink`s. The nine map roles Windows names by token (`@map.land`, `@map.water`, `@map.land.stroke`, `@map.separator`, `@map.selection`, `@map.label`, `@map.label.halo`, `@map.scalebar.bg`, `@map.scalebar.ink`) become `Viz.Ink` tags, and `Viz.Palette` gains their colours for light, dark and print.
- `high_contrast_stroke_widths` and the High Contrast branches go. On macOS the semantic colours already follow Increase Contrast.
- The map's controls are AppKit controls over the canvas with `Canvas.hud`: zoom and reset buttons, camera presets as a `Ui.segmented`, a selection count with a Clear button, the legend and the attribution. Windows draws them with Fluent.
- Labels are culled in Roc, greedily in priority order, with widths from `Viz.measure` or from `Text.measure_labels!` when a job supplies them. Windows culls in its host.
- A halo behind a label is the label's text stroked in the halo ink, then filled.
- The 7 `Bool` props become tags.
- Geometry is a `Geometry` value the app builds or reads. Windows also loads `.rgeo` assets by name and validates them at build time; see the open questions.

## Host work

None. `GeoMap.map` is a `Canvas.view` with a `Ui.overlay` for its controls.

## Modelling

Quint: this issue adds no host state, so it adds no model.

roc-star: a new family `tests/star/geomap/`. Windows has no suite for `GeoMap`, so the properties are new.

`correctness.roc`:

- `classify`: breaks are ascending; every `Ok` value falls in exactly one class and that class's stop contains it; `Missing` and `Insufficient` stay as they are and get no colour from the ramp; `Quantile(k)` class sizes differ by at most the number of ties at a break; `CustomBreaks` returns its breaks unchanged.
- `contrast_ratio` is symmetric, is 1 for equal colours and 21 for black on white, and equals the WCAG formula computed in the suite.
- `audit_palette` flags exactly the pairs whose ratio is under the threshold.
- `simulate_cvd` returns a colour inside the sRGB cube and leaves greys unchanged.
- `proportional_diameters`: area is proportional to value, the largest value gets the maximum diameter, and no diameter is negative.
- `build_flow_arcs`: opposite flows between two places get arcs on opposite sides; each flow yields one arc; widths are monotonic in volume.
- Lowering: every region with a value yields one pick group with the region's id; a selection of ids highlights exactly those regions; label culling never keeps two labels whose boxes intersect and always keeps the highest-priority label.

`perf.roc`: `classify` with `Quantile` and `NaturalBreaks` is at most `NLogN` in values for 64 to 65,536; `EqualInterval` is `Linear`; lowering a choropleth is `Linear` in vertices; label culling is `NLogN` in labels; `build_flow_arcs` is `Linear` in flows.

## Tests

`tests/apps/viz` shows a map of twelve hand-made regions:

- A click on a region reports its id and the highlight outlines it.
- An option-drag around three regions selects those three and the count reads "3 selected"; Clear empties it.
- A pinch zooms about the pointer; "Reset" returns to the rest view; a preset button fits its bounds.
- Labels that would overlap at rest appear after a zoom.
- A region with `Missing` data is drawn in the no-data ink.

`bench/atlas` draws the largest geometry Harbourline ships and reports frame times for a scripted pan with `ROC_BENCH=1`, beside `bench/grid` and `bench/rows`. Its numbers decide the two open questions of "Compose a surface from layers that each have a view transform".

## Documentation

- `docs/data.adoc`, a new section "GeoMap" (reference): the layers in drawing order, the classification modes, the palette audit's functions, selection, labels and their culling, and the limits (65,536 points a frame, 1,024 named regions for VoiceOver).
- `docs/visualize.adoc` (how-to): "Shade a map and choose its classes", written against Harbourline's Territories screen: when each classification misleads, how to choose and audit a palette, and that a dense map needs its table.
- Release note: "New module `GeoMap`: choropleths, symbols, flows and labels on a zoomable map, with palette audits."

## Examples

Harbourline (`examples/business-dashboard`) gets its Territories screen, which takes what the proposed `atlas` app was for. The depots serve regions, so the screen shades each region by service level, sizes a symbol for each depot, lets the user lasso a group of regions to total them, and switches between quantile and equal-interval classes to show how the choice changes the picture. The geometry comes from Natural Earth, which is in the public domain.

This issue writes the chart code of that screen into the shell that "Add Harbourline, the one example that reads data from plots, maps and tables" builds. If the shell has not landed when this issue does, this issue is covered by `tests/apps/viz` and that issue writes the code.

The reader learns how rows join geometry by key and that the classification is one prop.

"Add Harbourline, the one example that reads data from plots, maps and tables" leaves one question open: if the geometry pushes the app's build past what `tests/cost/` allows, the map stays out of the app. `bench/atlas` holds the frame-time harness either way, and the twelve hand-made regions of the specs go to `tests/apps/viz`.

## Open questions

- How does an app load map geometry that ships with it? Nothing reads a bundled file's bytes today except image assets (`platform/Ui.roc:666-671`). Recommendation: Harbourline's geometry is a Roc module of `Geometry.build` input, generated from the source data by a script. Loading a `.rgeo` file follows "Open a packaged asset as a `File`", when a job can read such a file's bytes.
- Should the tool validate geometry files at build time, as `windows.roc build` does? Recommendation: not until assets can be loaded. When it comes, it is pure Roc in `cli/`, so it runs on any system.

## References

- Windows: `platform/GeoMap.roc`, `docs/guide-graphics-charts-maps.adoc` ("Accessible thematic maps with `GeoMap`", "Choose a palette and check contrast", "Pair the map with a table"), `examples/graphics`.
- Natural Earth terms of use: https://www.naturalearthdata.com/about/terms-of-use/
