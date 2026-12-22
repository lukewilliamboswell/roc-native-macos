---
title: Port GeoMap on Canvas
area: pure-roc
kind: feature
size: L
depends_on: ["Add Canvas for layered, zoomable, pickable drawings in world coordinates", "Port the Viz plan model, ChartCore and SVG export", "Port Radix, Evidence, Reports, MarkIds and Geometry", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/GeoMap.roc, platform/Viz.roc, platform/main.roc, platform/test.roc, tests/star/geomap, docs/data.adoc, bench/atlas, docs/visualize.adoc, docs/search-config.tsv, examples/business-dashboard, tests/apps/viz]
---

An app can show a thematic map: regions shaded by a classified value, symbols sized by a quantity, flows between places, coverage zones, and place labels, on a map the user pans, zooms, and selects from. The module also checks a palette for contrast and colour-vision deficiency before the map ships. Today nothing in the platform draws a map. `GeoMap` is copied from `roc-native-windows` (`roc-native-windows/platform/GeoMap.roc`, 2,785 lines over `Canvas`); sharing it between the two platforms is later work. Its classification, palette, and flow geometry (`roc-native-windows/platform/GeoMap.roc:364-774`) are pure and port directly; its layers and controls are written against the macOS `Canvas` and AppKit.

## Proposed API

```roc
GeoMap := [].{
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

	CameraPreset := { label : Str, world : Canvas.WorldRect }
	MapProps(ctx) := {
		label : Str,
		geometry : Signal(ctx, Geometry),
		viewport : Signal(ctx, Canvas.Viewport),
		on_viewport : HandlerOf(ctx, Canvas.Viewport),
		layers : List(MapLayer(ctx)),
		presets : List(CameraPreset) ?? [],
		selected : Signal(ctx, List(U32)) ?? Engine.const([]),
		on_select : [Ignored, Handled(HandlerOf(ctx, List(U32)))] ?? Ignored,
		attribution : Str ?? "",
		palette : Viz.Palette ?? Viz.default_palette,
		width : Ui.Length ?? Fill,
		height : Ui.Length ?? Fixed(360),
	}

	map : MapProps(ctx) -> Elem(ctx)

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
GeoMap.map({
	label: "Sales by state",
	geometry: states,
	viewport,
	on_viewport: set_viewport,
	layers: [BaseOutline({}), Choropleth({ values: sales, mode: Quantile(5), palette: Sequential(Blues) }), Labels({ names })],
})
```

Layer names, `classify`, and the palette functions follow `roc-native-windows` (`roc-native-windows/platform/GeoMap.roc:138-998`, `roc-native-windows/docs/guide-graphics-charts-maps.adoc` "Accessible thematic maps with `GeoMap`"), with `proportional_diameters` taking `{ min_diameter, max_diameter }` instead of two adjacent `F32` arguments. What changes:

- `RasterUnderlay` is not ported. It needs image marks in a scene, which wait for "Show an image from a file handle or from the app's own pixels".
- Colours are `Rgb` records and `Viz.Ink` tags. The nine map roles `roc-native-windows` names by token (`@map.land`, `@map.water`, `@map.land.stroke`, `@map.separator`, `@map.selection`, `@map.label`, `@map.label.halo`, `@map.scalebar.bg`, `@map.scalebar.ink`) become `Viz.Ink` tags (`MapLand`, `MapWater`, `MapLandStroke`, `MapSeparator`, `MapSelection`, `MapLabel`, `MapLabelHalo`, `MapScalebarBg`, `MapScalebarInk`), and `Viz.Palette` gains their light, dark, and print swatches.
- `high_contrast_stroke_widths` and the High Contrast branches go: macOS semantic colours already follow Increase Contrast.
- The map's controls are AppKit controls over the canvas with `Canvas.hud`: zoom and reset buttons, camera presets as a `Ui.segmented`, a selection count with a Clear button, the legend, and the attribution.
- Labels are culled in Roc, greedily in priority order, with widths from `Viz.measure` (or `Text.measure_labels!` when a job supplies them).
- A halo behind a label is the label's text stroked in `MapLabelHalo`, then filled in `MapLabel`.
- All 7 `Bool` props (`show_legend`, `show_scalebar`, `allow_lasso`, etc.) become closed tag unions (`[Shown, Hidden]`, `[NoLasso, AllowLasso]`).
- Geometry is a `Geometry` value the app builds or reads.

### Projection, GeoJSON/geometry, and classification edge cases

Geometry rings and `build_flow_arcs` crossing `±180°` longitude split or unwrap across the antimeridian so segments never streak across the full world width. Polar latitudes clamp to Web Mercator limits (`±85.05112878°`) before projection so `tan` and `log` never produce `Inf` or `NaN`.

Rings with fewer than 3 vertices, zero area, unclosed endpoints, or `NaN`/`Inf` coordinates are skipped cleanly; an empty `Geometry` renders the base water or empty state without dividing by zero.

Non-finite (`NaN`/`Inf`) values in `classify` are treated as `Missing`. Empty or all-`Missing` inputs yield an empty or no-data classification, zero-variance (`min == max`) inputs place all finite values in class `0`, `k == 0` clamps to `1`, `k > unique_count` clamps to `unique_count`, and unsorted `CustomBreaks` are sorted before binning. `proportional_diameters` clamps negative or non-finite values to `0`, swaps `min_diameter`/`max_diameter` if inverted, and returns `0` for all-zero inputs. `build_flow_arcs` skips records with non-finite coordinates or non-positive volumes and clamps `segments` to `[2, 64]`.

Maps obey `Canvas`'s `65,536`-point per-frame ceiling and `1,024` named-region VoiceOver ceiling (maps above `1,024` regions expose one image and direct users to the paired `Canvas.data_table`).

## Host work

None. `GeoMap.map` is a `Canvas.view` with `Canvas.hud` overlays for its controls.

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
- Lowering: every region with a value yields one pick group with the region's id; a selection of ids highlights those regions; label culling never keeps two labels whose boxes intersect and always keeps the highest-priority label; polar and degenerate-polygon inputs emit only finite coordinates.

`perf.roc`: `classify` with `Quantile` and `NaturalBreaks` is at most `NLogN` in values for 64 to 65,536; `EqualInterval` is `Linear`; lowering a choropleth is `Linear` in vertices; label culling is `NLogN` in labels; `build_flow_arcs` is `Linear` in flows.

## Tests

`tests/apps/viz` shows a map of twelve hand-made regions:

- A click on a region reports its id and the highlight outlines it.
- An option-drag around three regions selects those three and the count reads "3 selected"; Clear empties it.
- A pinch zooms about the pointer; "Reset" returns to the rest view; a preset button fits its bounds.
- Labels that would overlap at rest appear after a zoom.
- A region with `Missing` data is drawn in the no-data ink (`MapLand`).

`bench/atlas` draws the largest geometry Harbourline ships and reports frame times for a scripted pan with `ROC_BENCH=1`, beside `bench/grid` and `bench/rows`. Its numbers decide whether `Ui.layered_surface` needs a bitmap gesture preview ("Compose a surface from layers that each have a view transform").

## Documentation

- `docs/data.adoc`, a new section "GeoMap" (reference): the layers in drawing order, the classification modes, palette audits, degenerate geometry/polar/antimeridian rules, selection, label culling, and the limits (`65,536` points a frame, `1,024` named regions for VoiceOver).
- `docs/visualize.adoc` (how-to): `[#shade-a-map]` "Shade a map and choose its classes", written with `// spec:` and `include::` against Harbourline's Territories screen: when each classification misleads, how to choose and audit a palette, and why a dense map pairs with a table.
- `docs/search-config.tsv`: `term` rows for `GeoMap` entries.
- Release note: "New module `GeoMap`: choropleths, symbols, flows and labels on a zoomable map, with palette audits."

## Examples

Harbourline (`examples/business-dashboard`) gets its Territories screen, which takes what the proposed `atlas` app was for. The depots serve regions, so the screen shades each region by service level, sizes a symbol for each depot, lets the user lasso a group of regions to total them, and switches between quantile and equal-interval classes to show how the choice changes the picture. The geometry comes from Natural Earth, which is in the public domain.

This issue writes the chart code of that screen into the shell that "Add Harbourline, the one example that reads data from plots, maps and tables" builds. If the shell has not landed when this issue does, this issue is covered by `tests/apps/viz` and that issue writes the code.

The reader learns how rows join geometry by key and that the classification is one prop.

If Harbourline's map geometry pushes its build cost past what `tests/cost/` allows, the map stays out of Harbourline while `bench/atlas` keeps the frame-time harness and `tests/apps/viz` keeps the twelve-region spec fixture.

## Decisions

- **Generate Harbourline's map geometry as a pure Roc `Geometry.build` module**: Until "Open a packaged asset as a `File`" lands (since only `Ui.image` reads bundled image assets today), generate Harbourline's Natural Earth geometry as a Roc source module via a build-time script.
- **Defer CLI geometry-asset validation until packaged `.rgeo` assets exist**: Add pure-Roc `.rgeo` validation in `cli/` (working across macOS, Linux, and Windows) alongside packaged asset loading rather than validating unused files now.

## Performance

- **What can grow:** Regions, vertices, labels, flows and pointer or gesture steps. A pan, a hover or a selection must not classify, project or lower the geometry again, and only the highlight layer may depend on the selection.
- **Record:** The `tests/apps/viz` map specs, `bench/atlas` for a pan of the largest geometry, and a scenario in `bench/app` with 100, 1,000 and 5,000 regions that selects one and changes one value. `tests/star/geomap/perf.roc` as the plan says.
- **Expected cost:** A pan step sends `view` attributes only. A selection sends the highlight layer only. A changed value classifies once and sends the choropleth layer, not the outlines. A zoom that culls labels again is `NLogN` in labels on every step and sends the label layer: cull at the end of a gesture or in zoom steps, and count how often it runs. Classifying and lowering large geometry belongs in a worker job.
- **Look for:** `Geometry` built again at each reference from a top-level value with an open type (`UPSTREAM_COMPILER_BUGS.md`). Text widths measured again per zoom step. The legend and controls re-laid out while panning. Halo and fill labels doubling the text marks, at 4 points each.
- **Queries:** `turns` and `allocations` per step, `syncs` for attributes, `workers` for classification jobs.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `platform/GeoMap.roc` is exposed and `platform/Viz.roc` adds the 9 `Viz.Ink` map tags (`MapLand`..`MapScalebarInk`) with light, dark, and print swatches in `Viz.Palette`.
- [ ] All referenced types (`Rgb`, `CvdKind`, `PaletteSpec`, `Classification`, `PaletteAudit`, `FlowRecord`, `FlowArcConfig`, `FlowGeometry`, `MapLayer` props, `MapProps`) are defined without `Bool` flags or unlabelled adjacent `F32` arguments (`proportional_diameters` uses `{ min_diameter, max_diameter }`).
- [ ] Antimeridian crossings, polar latitude clamping (`±85.05112878°`), degenerate/empty polygons, `NaN`/`Inf`/zero-variance/empty `classify` inputs, and negative `proportional_diameters` inputs produce finite, crash-free results within the `65,536`-point and `1,024`-VoiceOver-region limits.
- [ ] `tests/star/geomap/{correctness,perf}.roc` pass under `macos.roc star` (`NLogN` for `Quantile`/`NaturalBreaks`/label culling, `Linear` for `EqualInterval`/lowering/`build_flow_arcs`); `bench/atlas` reports scripted pan frame times.
- [ ] `tests/apps/viz` map specs, `docs/data.adoc`, `docs/visualize.adoc`, and `docs/search-config.tsv` are updated; `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- `roc-native-windows`: `platform/GeoMap.roc`, `docs/guide-graphics-charts-maps.adoc` ("Accessible thematic maps with `GeoMap`", "Choose a palette and check contrast", "Pair the map with a table"), `examples/graphics`.
- Natural Earth terms of use: https://www.naturalearthdata.com/about/terms-of-use/
