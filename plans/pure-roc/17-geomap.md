---
title: Show a thematic map with GeoMap
area: pure-roc
kind: feature
size: L
depends_on: ["Add Canvas for layered, zoomable, pickable drawings in world coordinates", "Port the Viz plan model, ChartCore and SVG export", "Port Radix, Evidence, Reports, MarkIds and Geometry", "Measure label widths in a worker job", "Show a Viz.Plan on a surface with Viz.view", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/GeoMap.roc, platform/Viz.roc, platform/main.roc, platform/test.roc, tests/star/geomap, docs/data.adoc, bench/atlas, docs/visualize.adoc, docs/search-config.tsv, examples/business-dashboard, tests/apps/viz]
---

An app can show a thematic map: regions shaded by a classified value, symbols sized by a quantity, flows between places, coverage zones, and place labels, on a map the user pans, zooms, and selects from. The module also checks a palette for contrast and colour-vision deficiency before the map ships. Today nothing in the platform draws a map.

**What is taken over, and what is new.** About 400 of the 2,785 lines of `roc-native-windows/platform/GeoMap.roc` are copied: the classification, the palettes with their audits, and the flow geometry (`:364-774`). They are pure. The names of the layers and the order in which they are drawn come from there too. New here are the declared form with its jobs, the drawing of each layer, the culling of labels for each zoom step, the lasso and the AppKit controls. Sharing the pure part between the two platforms is later work.

## Proposed API

A map of the app's own figures is a declaration, as a chart is ("Declare bar and line charts with Charts.chart"). The values cross to the job, and the geometry is already there:

```roc
sales = GeoMap.thematic({
	name: "example.org/sales-by-state",
	geometry: |_| States.geometry,
	layers: |values| [BaseOutline({}), Choropleth({ values, mode: Quantile(5), palette: Sequential(Blues) })],
	labels: Labels(|_| States.labels),
})

sales.view(values, { label: "Sales by state", viewport, on_viewport: set_viewport })
```

```roc
GeoMap := [].{
	## `geometry` and `labels` run once in the worker, which keeps what they
	## give and the labels' measured widths as its prepared state. `layers`
	## runs for each change of the data. The platform asks for the labels of
	## each zoom step and finds the regions in a lasso itself.
	Thematic(data) :: { .. }.{
		registrations : Thematic(data) -> List(Worker.Registration)
		view : Thematic(data), Signal(ctx, data), MapProps(ctx) -> Elem(ctx)
	}
	thematic : { name : Str, geometry : {} -> Geometry, layers : data -> List(MapLayer), labels : [NoLabels, Labels({} -> LabelData)] ?? NoLabels } -> Thematic(data)

	Rgb := { r : U8, g : U8, b : U8 }
	CvdKind : [Protanopia, Deuteranopia, Tritanopia]

	PaletteSpec : [
		Sequential(SequentialRamp),
		Diverging(DivergingRamp),
		Categorical(List(Rgb)),
	]
	Classification := {
		breaks : List(F64),
		bins : List([Class(U8), Missing, Insufficient]),
		colors : List(Rgb),
	}
	PaletteAudit := {
		min_ratio : F64,
		passing : [AllPass, FailingPairs(List({ first : U64, second : U64, ratio : F64 }))],
	}

	FlowRecord := {
		id : U32,
		from_lon : F64,
		from_lat : F64,
		to_lon : F64,
		to_lat : F64,
		volume : F64,
	}
	FlowArcConfig := { segments : U8 ?? 24, curvature : F32 ?? 0.2, min_width : F32 ?? 1, max_width : F32 ?? 8 }
	FlowGeometry := { x : List(F32), y : List(F32), runs : List(U32), widths : List(F32) }

	MapLayer : [
		BaseOutline(OutlineData),
		Choropleth(ChoroplethData),
		ProportionalSymbols(SymbolData),
		FlowLines(FlowData),
		Coverage(CoverageData),
		CustomLayer({ key : Str, data : Canvas.LayerData }),
	]

	## In a job: classify, project and draw a map. A `Picture` holds one
	## drawing for each layer, the legend's entries and the world's bounds.
	draw! : { geometry : Geometry, layers : List(MapLayer), palette : Viz.Palette ?? Viz.default_palette } => Try(Picture, Drawing.DrawingError)

	## In a job: draw the labels that fit at one zoom step.
	draw_labels! : LabelData, { step : I64 } => Try(Drawing, Drawing.DrawingError)

	CameraPreset := { label : Str, world : Canvas.WorldRect }
	MapProps(ctx) := {
		label : Str,
		## For an app with a task of its own: each zoom step, to draw labels.
		on_zoom_step : [Ignored, Handled(HandlerOf(ctx, I64))] ?? Ignored,
		viewport : Signal(ctx, Canvas.Viewport),
		on_viewport : HandlerOf(ctx, Canvas.Viewport),
		presets : List(CameraPreset) ?? [],
		selected : Signal(ctx, List(U32)) ?? Engine.const([]),
		on_select : [Ignored, Handled(HandlerOf(ctx, List(U32)))] ?? Ignored,
		## For an app with a task of its own: a lasso's end, in world units.
		## A job finds the regions with `Canvas.inside` and answers their ids.
		## A declared map reports them through `on_select`.
		on_lasso : [Ignored, Handled(HandlerOf(ctx, List({ x : F64, y : F64 })))] ?? Ignored,
		attribution : Str ?? "",
		width : Ui.Length ?? Fill,
		height : Ui.Length ?? Fixed(360),
	}

	## A picture and labels that the app's own task drew.
	map : { picture : Signal(ctx, [Waiting, Shown(Picture)]), labels : Signal(ctx, [NoLabels, Shown(Drawing)]) }, MapProps(ctx) -> Elem(ctx)

	ClassifyMode : [EqualInterval(U8), Quantile(U8), NaturalBreaks(U8), CustomBreaks(List(F64)), Categorical]
	classify : List(Try(F64, [Missing, Insufficient])), { mode : ClassifyMode, palette : PaletteSpec } -> Classification

	palette_colors : PaletteSpec -> List(Rgb)
	contrast_ratio : Rgb, Rgb -> F64
	simulate_cvd : CvdKind, Rgb -> Rgb
	audit_palette : List(Rgb), { background : Rgb, min_contrast : F64 } -> PaletteAudit

	proportional_diameters : List(F64), { min_diameter : F32, max_diameter : F32 } -> List(F32)
	build_flow_arcs : List(FlowRecord), FlowArcConfig -> FlowGeometry
}
```

```roc
# Geometry from a file the user chose. In the app's own task:
GeoMap.draw!({ geometry: states, layers: [BaseOutline({}), Choropleth({ values: sales, mode: Quantile(5), palette: Sequential(Blues) })] })

# On the page:
GeoMap.map({ picture, labels }, { label: "Sales by state", on_zoom_step: ask_labels, viewport, on_viewport: set_viewport })
```

Layer names, `classify`, and the palette functions follow `roc-native-windows` (`roc-native-windows/platform/GeoMap.roc:138-998`, `roc-native-windows/docs/guide-graphics-charts-maps.adoc` "Accessible thematic maps with `GeoMap`"), with `proportional_diameters` taking `{ min_diameter, max_diameter }` instead of two adjacent `F32` arguments. What changes:

- The geometry and the values stay in the job, which keeps the geometry as a prepared state, and the page has drawings. `SelectionHighlight` is not a layer: the host outlines the selected ids in the drawing (`Ui.Highlight`), so a selection sends ids.

- `RasterUnderlay` is not ported. It needs image marks in a scene, which wait for "Show an image from a file handle or from the app's own pixels".
- Colours are `Rgb` records and `Viz.Ink` tags. The nine map roles `roc-native-windows` names by token (`@map.land`, `@map.water`, `@map.land.stroke`, `@map.separator`, `@map.selection`, `@map.label`, `@map.label.halo`, `@map.scalebar.bg`, `@map.scalebar.ink`) become `Viz.Ink` tags (`MapLand`, `MapWater`, `MapLandStroke`, `MapSeparator`, `MapSelection`, `MapLabel`, `MapLabelHalo`, `MapScalebarBg`, `MapScalebarInk`), and `Viz.Palette` gains their light, dark, and print swatches.
- `high_contrast_stroke_widths` and the High Contrast branches go: macOS semantic colours already follow Increase Contrast.
- The map's controls are AppKit controls over the canvas with `Canvas.hud`: zoom and reset buttons, camera presets as a `Ui.segmented`, a selection count with a Clear button, the legend, and the attribution.
- Labels are culled in the job, greedily in priority order, with widths from `Text.measure_labels!`, once for each zoom step. A step is a factor of the square root of 2. Between steps the labels stay the same size on screen and move with the map. A label that was dropped at one step can appear at the next. The widths are measured once and kept in the prepared state. A grid finds the labels near each one, so it is not compared with all that were kept.
- A halo behind a label is the label's text stroked in `MapLabelHalo`, then filled in `MapLabel`.
- All 7 `Bool` props (`show_legend`, `show_scalebar`, `allow_lasso`, etc.) become closed tag unions (`[Shown, Hidden]`, `[NoLasso, AllowLasso]`).
- Geometry is a `Geometry` value that the job builds or reads.

### Projection, GeoJSON/geometry, and classification edge cases

Geometry rings and `build_flow_arcs` crossing `±180°` longitude split or unwrap across the antimeridian so segments never streak across the full world width. Polar latitudes clamp to Web Mercator limits (`±85.05112878°`) before projection so `tan` and `log` never produce `Inf` or `NaN`.

Rings with fewer than 3 vertices, zero area, unclosed endpoints, or `NaN`/`Inf` coordinates are skipped cleanly; an empty `Geometry` renders the base water or empty state without dividing by zero.

Non-finite (`NaN`/`Inf`) values in `classify` are treated as `Missing`. Empty or all-`Missing` inputs yield an empty or no-data classification, zero-variance (`min == max`) inputs place all finite values in class `0`, `k == 0` clamps to `1`, `k > unique_count` clamps to `unique_count`, and unsorted `CustomBreaks` are sorted before binning. `proportional_diameters` clamps negative or non-finite values to `0`, swaps `min_diameter`/`max_diameter` if inverted, and returns `0` for all-zero inputs. `build_flow_arcs` skips records with non-finite coordinates or non-positive volumes and clamps `segments` to `[2, 64]`.

A map obeys a drawing's limit of `1,048,576` points. VoiceOver and the keyboard reach every named region.

## First step: compile the forms

A complete app with `GeoMap.thematic`, and one that draws with `GeoMap.draw!` in its own task, compile and run against stubs with the pinned Roc before the rest is written. "Show a Viz.Plan on a surface with Viz.view" has settled the shared part. What is left is a prepared state made by two functions of the app, `geometry` and `labels`, and one value that registers more than one task. If either does not work with Roc 0.1.0, the form changes first: `registrations` can take the functions, and labels can be a declaration of their own.

## Host work

None. `GeoMap.map` is a `Canvas.view` over the picture's drawings, with `Canvas.hud` overlays for its controls.

## Modelling

Quint: this issue adds no host state, so it adds no model.

roc-star: a new family `tests/star/geomap/`. `roc-native-windows` has no suite for `GeoMap`, so the properties are new.

`correctness.roc`:

- `classify`: breaks are ascending; every finite `Ok` value falls in one class and that class's stop contains it; `Missing`, `Insufficient`, and non-finite inputs get no colour from the ramp; `Quantile(k)` class sizes differ by at most the number of ties at a break; zero-variance and empty inputs never divide by zero; `CustomBreaks` keeps its stops in ascending order.
- `contrast_ratio` is symmetric, is `1` for equal colours and `21` for black on white, and equals the WCAG formula computed in the suite.
- `audit_palette` flags the pairs whose ratio is under the threshold.
- `simulate_cvd` returns a colour inside the sRGB cube and leaves greys unchanged.
- `proportional_diameters`: area is proportional to positive finite value, the largest value gets `max_diameter`, and no diameter is negative or non-finite.
- `build_flow_arcs`: opposite flows between two places get arcs on opposite sides; antimeridian-crossing flows split or unwrap cleanly; each valid flow yields one arc; widths are monotonic in volume.
- Lowering: every region with a value yields one pick group with the region's id; label culling never keeps two labels whose boxes intersect and always keeps the highest-priority label; polar and degenerate-polygon inputs emit only finite coordinates.

`perf.roc`: `classify` with `Quantile` and `NaturalBreaks` is at most `NLogN` in values for 64 to 65,536; `EqualInterval` is `Linear`; lowering a choropleth is `Linear` in vertices; label culling is `NLogN` in labels; `build_flow_arcs` is `Linear` in flows.

## Tests

`tests/apps/viz` shows a map of twelve hand-made regions:

- A changed value asks one job, and the geometry is prepared once however often the values change.
- A click on a region reports its id and the highlight outlines it.
- An option-drag around three regions selects those three and the count reads "3 selected"; Clear empties it.
- A pinch zooms about the pointer; "Reset" returns to the rest view; a preset button fits its bounds.
- Labels that would overlap at rest appear after a zoom. A pinch across one zoom step asks for labels once, and a pan asks for none.
- Selecting a region has `mark-decode` and `layer-draw` 0.
- A region with `Missing` data is drawn in the no-data ink (`MapLand`).

`bench/atlas` draws the largest geometry Harbourline ships and records a scripted pan with `ROC_BENCH=1`, beside `bench/app`. It bounds the main thread's part of a pan step as `constant` in the geometry, whose picture is drawn off it ("Build a large drawing in a worker job").

## Documentation

- `docs/data.adoc`, a new section "GeoMap" (reference): the layers in drawing order, the classification modes, palette audits, degenerate geometry/polar/antimeridian rules, selection, label culling, and the limit of `1,048,576` points in a drawing.
- `docs/visualize.adoc` (how-to): `[#shade-a-map]` "Shade a map and choose its classes", written with `[specs=…]` and `include::` against Harbourline's Territories screen: when each classification misleads, how to choose and audit a palette, and why a dense map pairs with a table.
- `docs/search-config.tsv`: `term` rows for `GeoMap` entries.
- Release note: "New module `GeoMap`: choropleths, symbols, flows and labels on a zoomable map, with palette audits."

## Examples

Harbourline (`examples/business-dashboard`) gets its Territories screen, which takes what the proposed `atlas` app was for. The depots serve regions, so the screen shades each region by service level, sizes a symbol for each depot, lets the user lasso a group of regions to total them, and switches between quantile and equal-interval classes to show how the choice changes the picture. The geometry comes from Natural Earth, which is in the public domain.

This issue writes the chart code of that screen into the shell that "Add Harbourline, the one example that reads data from plots, maps and tables" builds. If the shell has not landed when this issue does, this issue is covered by `tests/apps/viz` and that issue writes the code.

The screen declares its map with `GeoMap.thematic`, because the service levels are in the store and the geometry is a module. The reader learns how rows join geometry by key and that the classification is one prop.

If Harbourline's map geometry pushes its build cost past what `tests/cost/` allows, the map stays out of Harbourline while `bench/atlas` keeps the frame-time harness and `tests/apps/viz` keeps the twelve-region spec fixture.

## Decisions

- **Generate Harbourline's map geometry as a pure Roc `Geometry.build` module**: Generate Harbourline's Natural Earth geometry as a Roc source module via a build-time script. This was decided when an app could not open a file that it ships. `Files.asset!` now can, so compare the two before you start.
- **Defer CLI geometry-asset validation until packaged `.rgeo` assets exist**: Add pure-Roc `.rgeo` validation in `cli/` (working across macOS, Linux, and Windows) alongside packaged asset loading rather than validating unused files now.

## Performance

- **What can grow:** Regions, vertices, labels, flows and pointer or gesture steps. A pan, a hover or a selection must not classify, project or lower the geometry again, and only the highlight layer may depend on the selection.
- **Record:** The `tests/apps/viz` map specs, `bench/atlas` for a pan of the largest geometry, and a scenario in `bench/app` with 100, 1,000 and 5,000 regions that selects one and changes one value. `tests/star/geomap/perf.roc` as the plan says.
- **Expected cost:** A declared map sends one number for each region when the data changes, as a `Column`, up to 64 KiB, and never its geometry. A pan step sends `view` attributes only. A selection sends its ids only. A changed value is one job that classifies once and draws the choropleth, not the outlines, and one answer. A zoom step asks one job for the labels, near linear in them, at most once for each factor of the square root of 2 however many events the gesture has. The page's part of each is `constant` in regions, vertices and labels.
- **Look for:** `Geometry` built again at each reference from a top-level value with an open type (`UPSTREAM_COMPILER_BUGS.md`). Text widths measured again per zoom step. Geometry read or projected again for a new value or a zoom step. The legend and controls re-laid out while panning. Halo and fill labels doubling the text marks, at 4 points each.
- **Queries:** `growth`, `turns` and `allocations` per step, `syncs` for attributes, `workers` for classification and label jobs, `idle_work` for pictures.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `platform/GeoMap.roc` is exposed and `platform/Viz.roc` adds the 9 `Viz.Ink` map tags (`MapLand`..`MapScalebarInk`) with light, dark, and print swatches in `Viz.Palette`.
- [ ] Both complete apps compiled against stubs before the rest was written.
- [ ] `GeoMap.thematic` shows a map from the page's own values with no task, zoom step or lasso job of the author's.
- [ ] All referenced types (`Rgb`, `CvdKind`, `PaletteSpec`, `Classification`, `PaletteAudit`, `FlowRecord`, `FlowArcConfig`, `FlowGeometry`, `MapLayer` props, `MapProps`) are defined without `Bool` flags or unlabelled adjacent `F32` arguments (`proportional_diameters` uses `{ min_diameter, max_diameter }`).
- [ ] Antimeridian crossings, polar latitude clamping (`±85.05112878°`), degenerate/empty polygons, `NaN`/`Inf`/zero-variance/empty `classify` inputs, and negative `proportional_diameters` inputs produce finite, crash-free results within a drawing's limit.
- [ ] `tests/star/geomap/{correctness,perf}.roc` pass under `macos.roc star` (`NLogN` for `Quantile`/`NaturalBreaks`/label culling, `Linear` for `EqualInterval`/lowering/`build_flow_arcs`); `bench/atlas` bounds the page's part of a scripted pan.
- [ ] `tests/apps/viz` map specs, `docs/data.adoc`, `docs/visualize.adoc`, and `docs/search-config.tsv` are updated; `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- `roc-native-windows`: `platform/GeoMap.roc`, `docs/guide-graphics-charts-maps.adoc` ("Accessible thematic maps with `GeoMap`", "Choose a palette and check contrast", "Pair the map with a table"), `examples/graphics`.
- Natural Earth terms of use: https://www.naturalearthdata.com/about/terms-of-use/
