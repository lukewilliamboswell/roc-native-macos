---
title: Add Harbourline, the one example that reads data from plots, maps and tables
area: examples
kind: feature
size: L
depends_on: ["Set the bar for examples and check its layout rules in the gate", "Check pure Roc with roc-star correctness and performance suites", "Port the plot, comparison and scorecard planners", "Add Grants and refuse services an app did not declare"]
needs_roc_signals_release: no
touches: [examples/business-dashboard (new), docs/images/business-dashboard.gif, docs/images/business-dashboard.png, docs/visualize.adoc, docs/examples.adoc, docs/data.adoc, README.md, scripts/star.roc, sbom/examples.json]
---

Harbourline is the single new example this roadmap adds (`examples/business-dashboard`), adapted from the Windows example of the same name. The user operates three refrigerated port depots (`NorthQuay`, `SouthPier`, `EastDock`) across a 13-week quarter: reading weekly demand, capacity, service level, handoffs, financial ledger, and territory performance, choosing one response to each week's operational incident, and hitting three end-of-quarter scorecard targets. No other example holds quantitative series, maps, and financial ledgers, so Harbourline carries the platform's visualization and reporting stack without turning the other eight apps into fixtures.

## What this shell issue builds and module boundaries

This issue owns the shell, the pure `logic/` package, the deterministic fixture dataset, fallback data tables, and the `tests/star/` suite. Each visualization issue owns adding its plots, charts, map, exports, or form controls into the corresponding screen once both exist (whichever lands second wires the screen):

| Screen / capability | Harbourline shell (this issue) | Added by visualization / feature issue |
|---|---|---|
| Window, 7-screen `Ui.tabs` (`Weekly`, `Drivers`, `Service`, `Finance`, `Handoffs`, `Evidence`, `Territories`), week advance, incident `Ui.radio_group` / choice, scorecard bar, fallback tables | Owned here | None |
| `Weekly`, `Drivers`, `Service`, `Evidence` plots (`Plots`, `ComparisonPlots`, `Scorecards`) | Fallback `Ui.table_list` / summary rows | "Show a Viz.Plan on a surface with Viz.view" |
| `Handoffs` flow/tree/roadmap diagrams | Fallback route & handoff table | "Port Diagrams and add the roc-graph-layout package" + "Show a Viz.Plan on a surface with Viz.view" |
| `Finance` (`Charts.line_chart` with brush zoom, `Charts.bar_chart` spending, `Charts.histogram`, per-depot `Charts.sparkline`) & `"Inspect depot"` `Charts.bar_chart` | Fallback ledger & depot tables | "Draw bar and line charts with Charts", and for the histogram and the sparklines "Add the other charts and the micro charts to Charts" |
| `Territories` (`GeoMap.map` choropleth by `service_bps`, depot `ProportionalSymbols`, lasso total, `Quantile`/`EqualInterval` switch) | Territory table + `logic/Geography.roc` polygon dataset | "Show a thematic map with GeoMap" |
| Linked `Canvas.with_table` / `Viz.table` / `Charts.chart_card` selection and `Edit > Copy` (`Canvas.copy_picture`, adding `Grants.clipboard` and `Grants.files`) | Independent tables | "Pair a canvas with a data table, and copy or export it" |
| `"Propose an investment"` form (a `Ui.text_field` for the amount, date picker, category `combo_box`, `Forms.Check`) | Basic placeholder / validation hook in `logic/Ledger.roc`. The first typed amount adds `Format.read_decimal : Str, Region -> Try(Dec, [Empty, NotANumber, TooLarge])` to `Format`, the inverse of `Format.decimal` with the signs and digits of the region. A group separator counts only where the region puts one, and the text stays as the person typed it | "Offer matches as a person types with Forms.suggestions" |
| Label-measured `Service` layout in a worker job (`Text.measure_labels!`) | Heuristic width / fallback table | "Measure label widths in a worker job" |
| Frozen `Reports.freeze` / CSV export, SVG/PNG/PDF export (adding `Grants.files`), and a printed report (adding `Grants.print`) with its charts, for which this adds a block for drawings to `Print` | In-memory snapshot in `logic/` | "Port Radix, Evidence, Reports, MarkIds and Geometry", "Export a drawing surface as a PNG or PDF file", "Print a document from the app" |

## Data schema, `grants`, and `logic/` package

- Header and grants: `app [main, grants] { logic: "../logic/main.roc", pf: platform "../../../platform/main.roc" }` with `grants = Grants.none` in this shell issue (checked with `expect Grants.check(grants) == Ok({})`). Later feature issues extend Harbourline's `grants` export as they wire their capabilities into `examples/business-dashboard`: "Show a Viz.Plan on a surface with Viz.view" adds `Grants.workers`, "Export a drawing surface as a PNG or PDF file" adds `Grants.files`, and "Pair a canvas with a data table, and copy or export it" adds `Grants.clipboard` and `Grants.files`.
- `logic/main.roc` (`package [Harbourline, Ledger, Geography] {}`, zero `pf.` imports so `tests/star/` compiles cleanly on `roc-star`'s platform; `src/` adapts exact scaled integer amounts to builtin `Dec`, `Plots`, `Charts`, `GeoMap`, and `Reports` at the screen boundary):
  - `logic/Harbourline.roc`:
    - `DepotId : [NorthQuay, SouthPier, EastDock]`
    - `Screen : [Weekly, Drivers, Service, Finance, Handoffs, Evidence, Territories]`
    - `IncidentKind : [CompressorFault, PortDelay, ColdSnap, CustomsHold, PowerSag, RouteClosure]`
    - `ResponseChoice : [OvertimeShift, RerouteLoad, RentReefer, HoldInventory]`
    - `DepotWeek := { depot : DepotId, demand_cases : U64, capacity_cases : U64, fulfilled_cases : U64, revenue_cents : I128, cost_cents : I128, on_time_bps : U32 }`
    - `WeekRecord := { week : U8, depots : List(DepotWeek), incident : IncidentKind, prompt : Str }` (`1..=13`)
    - `QuarterTarget := { service_bps_min : U32, margin_bps_min : U32, max_spoilage_cases : U64 }`
    - `QuarterState := { week : U8, history : List(WeekRecord), pending_response : [Undecided, Chosen(ResponseChoice)], outcome : [InProgress, Passed, Missed(List(Str))] }`
    - Pure transitions and checks: `initial_quarter : () -> QuarterState` (deterministic 13-week baseline dataset with no runtime randomness, network, or disk dependency), `choose_response`, `advance_week : QuarterState -> Try(QuarterState, [NeedResponse, QuarterComplete])`, `scorecard`, `reconcile_week : WeekRecord -> Try({}, [CapacityMismatch, NegativeDemand])`.
  - `logic/Ledger.roc`:
    - `Money := { cents : I128 }` with `ratio_half_even : { num : I128, den : I128, scale : U32 } -> Try(I128, [DivisionByZero, Overflow])` (never `F64` for money).
    - `Category : [ColdStorage, Linehaul, PortFees, Maintenance, CapitalInvest]`
    - `Posting := { id : U64, week : U8, depot : DepotId, category : Category, amount_cents : I128, note : Str }`
    - `Commitment := { week : U8, depot : DepotId, category : Category, amount_cents : I128, status : [Proposed, Committed] }`
    - `propose_investment : List(Commitment), { week : U8, depot : DepotId, category : Category, amount_cents : I128 } -> Try(List(Commitment), [NonPositiveAmount, UnknownWeek])`
    - `reconcile_ledger : List(Posting), List(Commitment) -> { balance_cents : I128, by_category : List({ category : Category, total_cents : I128 }), route_totals : List({ depot : DepotId, total_cents : I128 }) }`
  - `logic/Geography.roc`:
    - `TerritoryId := Str`
    - `Territory := { id : TerritoryId, name : Str, depot : DepotId, service_bps : U32, demand_cases : U64, polygons : List(List({ x : F32, y : F32 })), label_at : { x : F32, y : F32 } }`
    - `territories : List(Territory)`: deterministic simplified Natural Earth regional polygons (15 territories across the three depot regions, ~2,400 total finite vertices, zero empty polygons).
    - `classify_services : List(Territory), [EqualInterval(U8), Quantile(U8)] -> List({ id : TerritoryId, class_index : U8 })` (deterministic regardless of input territory order).
    - `lasso_total : List(Territory), List(TerritoryId) -> { count : U64, demand_cases : U64, weighted_service_bps : U32 }` (deduplicates selected IDs via `Dict` so repeated IDs never double-count).
- Tables in `src/` render rows via `Engine.Rows.from_list` / `distinct` keyed by `(week, depot)`, `posting.id`, or `territory.id`.
- `assets/icon.png` (1024x1024 PNG), `assets/CREDITS.md` (crediting Natural Earth public domain geometry), `sbom/examples.json` entry, `macos.json` (`"Harbourline"`), and `README.md` (at most 40 lines).

## Host work

None.

## Modelling

Quint: none. The app adds no host state machine.

roc-star, over `logic/` (registered in `scripts/star.roc`):

- `examples/business-dashboard/tests/star/correctness.roc`:
  - Quarter reconciliation invariants hold across arbitrary row signs, depot permutations, and withheld/missing observations;
  - `Ledger.ratio_half_even` agrees with exact rational half-even rounding across scales and refuses `den == 0` (`DivisionByZero`) or `I128` overflow (`Overflow`);
  - `Ledger.propose_investment` refuses `amount_cents <= 0` and `week == 0` or `week > 13`; `reconcile_ledger` route and category totals match independent summation;
  - `Harbourline.advance_week` refuses advancing without a chosen response (`NeedResponse`) and refuses advancing past week 13 (`QuarterComplete`); scorecard basis points stay in `0..=10_000`;
  - `Geography.classify_services` returns identical `class_index` per territory under any permutation of the input list; `lasso_total` equals the deduplicated sum of selected territory demands;
  - Plus the ported Windows mark-identity, projection, and hierarchy/cycle-rejection properties over `Viz`/`Plots` inputs built from `logic/`.
- `examples/business-dashboard/tests/star/perf.roc`:
  - `advance_quarter` over 13 to 208 weeks (`max_growth: Linear`);
  - `reconcile_ledger` over 250 to 8,000 postings (`max_growth: Linear`);
  - `classify_services` over 250 to 8,000 territories (`max_growth: NLogN`);
  - `expect` bounds verifying output lengths.

## Tests

- Shell specs (built with this issue, portable, with no `(renderer metal)`): `weekly`, `drivers`, `service`, `validation` (refuses advancing week without choosing a response, refuses invalid investment amount), `keyboard` (tab navigation and incident choice via keys), and `demo.scm` (recording `docs/images/business-dashboard.gif` for root `README.md` only and `docs/images/business-dashboard.png` via `(screenshot ...)` for `examples/business-dashboard/README.md` and `docs/visualize.adoc`).
- Screen specs added/updated as each visualization issue wires its screen: `finance` ("Draw bar and line charts with Charts"), `handoffs` ("Port Diagrams and add the roc-graph-layout package" / "Show a Viz.Plan on a surface with Viz.view"), `evidence` ("Show a Viz.Plan on a surface with Viz.view" / "Port Radix, Evidence, Reports, MarkIds and Geometry"), `territories` ("Show a thematic map with GeoMap"), `investment` ("Offer matches as a person types with Forms.suggestions").
- Contrived empty-data / edge-case screens for all 27 plot constructors live in `tests/apps/viz`, not Harbourline.
- Unit `expect`s with `##` doc comments in `logic/{Harbourline,Ledger,Geography}.roc` and `src/main.roc` (`roc test`).

## Documentation

- `examples/business-dashboard/README.md`, short (at most 40 lines): what the quarter asks of the user, `docs/images/business-dashboard.png`, run/test commands, link to `docs/visualize.adoc`, and Natural Earth credit pointer (`assets/CREDITS.md`).
- `docs/visualize.adoc`: how-tos written against Harbourline screens (`"Show a plot beside its table"`, `"Export a report"`, `"Shade a map and choose its classes"`).
- `docs/data.adoc` (reference for `Viz`, `Plots`, `Diagrams`, `Canvas`, `Charts`, `GeoMap`, `Reports`, `Forms`) and `docs/ui.adoc` (`Ui.surface` / `Ui.layered_surface`) link to `docs/visualize.adoc`.
- `docs/examples.adoc` (reference): Harbourline row with purpose, keys, what its code teaches, and link to `docs/visualize.adoc`.
- `README.md`: adds the Harbourline tile (`docs/images/business-dashboard.gif`).
- Release notes: "New example `business-dashboard` (Harbourline) demonstrates plots, diagrams, charts, maps, reports, and multi-tab data tables."

## Examples

This is the example, Harbourline (`examples/business-dashboard`). Its code teaches turning quantitative operational data into plans, plots, charts, maps, and paired tables, with comments on each screen explaining which decision the view supports.

## Decisions

- **Ship simplified Natural Earth geometry directly in `logic/Geography.roc`**: Include a deterministic 15-territory simplified polygon dataset (~2,400 total vertices) in `logic/Geography.roc` with Natural Earth credited in `assets/CREDITS.md` and `sbom/examples.json`. This keeps Harbourline self-contained, stays well under a drawing's limit, keeps source size compact (~60 KiB), and leaves large multi-thousand-vertex stress coastlines in `bench/atlas` (`tests/cost/` records build timings without failing on valid map apps).
- **Keep `logic/` free of `pf.` imports using integer `Money` cents and basis points**: `logic/{Harbourline,Ledger,Geography}.roc` run under both `platform/main.roc` and `roc-star`, using exact `I128` cents and basis points (`0..=10_000`); `src/` adapts them to builtin `Dec` (for `Reports` and `Forms`) and `Viz`/`Plots`/`Charts`/`GeoMap` inputs.
- **Export `Grants.none` in the shell issue; add capability grants with their feature issues**: Keep `grants = Grants.none` while Harbourline renders pure Roc views, and update `grants` incrementally as capabilities land ("Show a Viz.Plan on a surface with Viz.view" adds `Grants.workers`, because a job plans and draws every picture, "Export a drawing surface as a PNG or PDF file" adds `Grants.files`, and "Pair a canvas with a data table, and copy or export it" adds `Grants.clipboard` and `Grants.files`).

## Performance

- **What can grow:** Rows in each table, postings the user adds and territory vertices. The dataset is fixed, so changing week or tab must cost what is shown, not what the quarter holds.
- **Record:** The `weekly`, `drivers`, `service` and `keyboard` specs for ordinary use. The roc-star suite keeps linear growth for `advance_quarter` and `reconcile_ledger` and NLogN for `classify_services`. A `bench/app` scenario is needed only if a screen shows a part no other scenario covers.
- **Expected cost:** Only the shown tab is mounted. A week advance is 1 turn whose commands follow the cells that changed, and lists materialize only rows in sight. A tab change creates the views of that screen. Nothing while idle.
- **Look for:** Ledger and scorecard totals recomputed for hidden screens, the 13-week dataset rebuilt at each reference, whole tables reloaded on a week change, and geometry classified again when only the week moved.
- **Queries:** `turns`, `syncs` (`view-create`, `list-reload`, `row-materialize`), `allocations` and `transitions`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `examples/business-dashboard/logic/{Harbourline,Ledger,Geography}.roc` (zero `pf.` imports) implement the 13-week x 3-depot deterministic dataset, exact integer `Money` / half-even ratio ledger, and 15-territory geometry/classification/lasso helpers with `##`-documented `expect`s.
- [ ] `examples/business-dashboard/src/main.roc` exports `grants = Grants.none`, implements the 7-screen `Ui.tabs` shell (`Weekly`, `Drivers`, `Service`, `Finance`, `Handoffs`, `Evidence`, `Territories`), week advance + incident response, scorecard targets, and `Engine.Rows.from_list` tables, with clear integration points for `Viz.view`, `Diagrams`, `Charts`, `GeoMap`, `Canvas.with_table`, `Forms`, and `Text.measure_labels!`.
- [ ] `examples/business-dashboard/{macos.json,README.md,assets/icon.png,assets/CREDITS.md}` and `sbom/examples.json` pass `Repo.example_problems` (README <= 40 lines, icon 1024x1024 PNG).
- [ ] `examples/business-dashboard/tests/star/correctness.roc` and `perf.roc` (`advance_quarter` `Linear`, `reconcile_ledger` `Linear`, `classify_services` `NLogN`) pass under `scripts/star.roc` and `macos.roc star`.
- [ ] Shell specs (`weekly`, `drivers`, `service`, `validation`, `keyboard`, `demo`) pass under `blueprint run check -- examples` (at least one portable spec), refreshing `docs/images/business-dashboard.{gif,png}`.
- [ ] `docs/visualize.adoc`, `docs/data.adoc`, `docs/examples.adoc`, and `README.md` are updated and pass `blueprint run check -- manual`, `blueprint run docs`, and `blueprint run check`.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- Windows precedent (`roc-native-windows`): `examples/business-dashboard/README.md`, `logic/Harbourline.roc`, `logic/Ledger.roc`, `tests/specs/`, `tests/star/correctness.roc`.
- Natural Earth terms of use: https://www.naturalearthdata.com/about/terms-of-use/
