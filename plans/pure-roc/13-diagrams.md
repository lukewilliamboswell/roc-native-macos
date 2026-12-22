---
title: Port Diagrams and add the roc-graph-layout package
area: pure-roc
kind: feature
size: L
depends_on: ["Port the Viz plan model, ChartCore and SVG export", "Name packages in the platform and document how an app uses one", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Diagrams.roc, platform/DiagramBounds.roc, platform/DiagramState.roc, platform/DiagramStrategy.roc, platform/DiagramLayout.roc, platform/DiagramSchedule.roc, platform/DiagramGraph.roc, platform/main.roc, platform/test.roc, tests/star/diagrams, THIRD_PARTY_LICENSES.md, sbom/composition.json, docs/data.adoc, examples/business-dashboard, docs/visualize.adoc, docs/architecture.adoc, docs/search-config.tsv]
---

An app can lay out a tree, an organisation chart, a directed graph with routed edges, swimlanes, a sequence diagram, a state machine, or a project roadmap from business keys and relationships, and get a `Viz.Plan` back. Today the platform has no layout code beyond AppKit's own for views. The seven modules are copied from `roc-native-windows` (3,470 lines of pure Roc); sharing them between the two platforms is later work. `DiagramGraph` and `DiagramLayout` call `roc-graph-layout` `0.4.0` for layered, force-directed, and tree placement and edge routing (`roc-native-windows/platform/DiagramGraph.roc:3-6`), so `platform/main.roc` and `platform/test.roc` declare that package.

## Proposed API

```roc
DiagramLayout := [].{
	Error : [
		EmptyGraph,
		InvalidBounds({ width : F32, height : F32 }),
		MissingRoot(Str),
		DuplicateNode(Str),
		UnknownNode({ edge : Str, node : Str }),
		CycleDetected(List(Str)),
		GraphTooLarge({ nodes : U64, edges : U64 }),
		InvalidSchedule({ task : Str, reason : Str }),
	]
}

DiagramSchedule := [].{
	GanttTask := {
		key : Str,
		label : Str,
		start_ms : I64,
		end_ms : I64,
		kind : [Task, Milestone] ?? Task,
		lane : Str ?? "",
		progress : F32 ?? 0,
	}

	GanttDependency := { from : Str, to : Str, kind : [FinishToStart, StartToStart] ?? FinishToStart }

	Workdays : [AllDays, Workdays({ closed_days : List(GregorianDate) })]

	Props := {
		title : Str,
		width : F32 ?? 800,
		height : F32 ?? 420,
		tasks : List(GanttTask),
		dependencies : List(GanttDependency) ?? [],
		calendar : Workdays ?? AllDays,
		locale : Format.LocaleInfo ?? Format.en_us,
		revision : U64 ?? 0,
	}
}

Diagrams := [].{
	Error : DiagramLayout.Error

	tree : TreeProps -> Try(Viz.Plan, Error)
	organisation : OrganisationProps -> Try(Viz.Plan, Error)
	quadrants : QuadrantProps -> Try(Viz.Plan, Error)
	directed : DirectedProps -> Try(Viz.Plan, Error)
	swimlanes : SwimlaneProps -> Try(Viz.Plan, Error)
	architecture : ArchitectureProps -> Try(Viz.Plan, Error)
	network : NetworkProps -> Try(Viz.Plan, Error)
	transitions : TransitionProps -> Try(Viz.Plan, Error)
	sequence : SequenceProps -> Try(Viz.Plan, Error)
	roadmap : DiagramSchedule.Props -> Try(Viz.Plan, Error)
	changes : DiagramStrategy.Changes -> Try(Viz.Plan, Error)
	matrix : DiagramStrategy.Matrix -> Try(Viz.Plan, Error)
	capabilities : DiagramStrategy.Capabilities -> Try(Viz.Plan, Error)
	ecosystem, overlaps : DiagramStrategy.Ecosystem -> Try(Viz.Plan, Error)
}
```

```roc
# In a job:
plan = Diagrams.tree({ title: "Support escalation", root: "tier-1", nodes })?
Viz.draw!(plan, {})
```

Names and props follow `roc-native-windows` (`roc-native-windows/platform/Diagrams.roc:42-737`), with any `Bool` props converted to closed tag unions. Three things change:

- In `roc-native-windows`, `Diagrams` imports `Charts` for `GanttTask` and `GanttDependency` (`roc-native-windows/platform/Diagrams.roc:674`, `roc-native-windows/platform/Charts.roc:1282-1300`). A planner should not need the canvas charts, so both types are defined in `DiagramSchedule`, and `Charts` takes them from there. `GanttTask.milestone : Bool` becomes `kind : [Task, Milestone]`.
- A working calendar's closed days are `GregorianDate`s. `roc-native-windows` writes `Workdays({ closed_days : List(I64) })`, where each number is any Unix millisecond inside the day in UTC (`roc-native-windows/platform/DiagramSchedule.roc:11-12`). Here it is `Workdays({ closed_days : List(GregorianDate) })`, and the weekend test is `roc-time`'s `GregorianDate.weekday`. A task's `start_ms` and `end_ms` stay instants in Unix milliseconds, as every chart's time axis holds them.
- `Viz.Ink` tags replace token strings, as in the plan model.

### Graph bounds, cycles, and routing fallbacks

Empty node sets return `Err(EmptyGraph)`, and non-positive or non-finite frame dimensions return `Err(InvalidBounds(...))`. Duplicate node keys are rejected in `O(N)` via `Dict` (`Err(DuplicateNode(key))`), while missing tree roots or edge endpoints referencing unknown keys return `Err(MissingRoot(key))` or `Err(UnknownNode({ edge, node }))`.

`tree`, `organisation`, and `roadmap` require acyclic graphs and return `Err(CycleDetected(walk))` listing the closed walk when a cycle exists. `directed`, `network`, `architecture`, `swimlanes`, and `transitions` accept cyclic and disconnected graphs, laying out each connected component inside the frame without infinite loops; self-loops render as compact loops or fall back cleanly.

Graphs exceeding `4,096` nodes or `16,384` edges return `Err(GraphTooLarge({ nodes, edges }))`. When obstacle-avoiding edge routing exceeds its bounded step budget per edge, the router records an `Issue` (`UnroutableEdge`) and preserves the edge in `plan.rows` instead of turning quadratic.

## Host work

None in Swift. The platform root gains `roc-graph-layout`:

- `platform/main.roc` and `platform/test.roc` add `graph: "https://github.com/lukewilliamboswell/roc-graph-layout/releases/download/0.4.0/..."` (the exact content-addressed bundle URL `roc-native-windows/platform/main.roc:17-20` names), beside `engine` and `time`. No package or app pins a compiler.
- `roc` fetches the package when an app builds on macOS, Linux, or Windows; `macos.roc build` still only writes files and runs `roc`.
- `THIRD_PARTY_LICENSES.md` lists `roc-graph-layout` `0.4.0` (UPL 1.0) beside `engine`, and `sbom/composition.json` adds its entry with the same basis as `engine`. The `pins` stage fails when either entry or `platform/test.roc` URL agreement is missing.
- No app imports `graph` directly: no builder takes or returns one of its types, so it stays internal to the seven diagram modules.

## Modelling

Quint: this issue adds no host state, so it adds no model.

roc-star: `tests/star/diagrams/`, a port of `roc-native-windows/tests/star/diagrams/correctness.roc` (541 lines) and `perf.roc` (208 lines). `platform/test.roc` exposes `Diagrams` and `DiagramSchedule`.

`correctness.roc` holds these properties, each from the `roc-native-windows` suite:

- Every business key shown on a mark has a row in the plan's table. The table may hold more keys when a route or label could not be drawn.
- Graph analysis agrees with an independent oracle: reachability, traces, and strongly connected components are checked against Warshall's transitive closure on generated four-vertex graphs covering branching paths, disconnected components, disjoint cycles, and self-loops.
- No routed edge segment crosses the interior of an unrelated card. A router that gives up on an edge moves it to the table and reports it in `issues`.
- Cards lie inside the drawing's bounds, and a nested group contains its members.
- Queue summaries tie equal observations, and a missing item has no measured wait.
- The working calendar counts weekends before 1970 and duplicate holiday closures once, and a closure on a weekend changes nothing.
- A state history generated as a legal stream replays without error, and repeated retries keep their identity.
- Folding either branch of a hierarchy with repeated labels keeps both department heads and one reporting link.
- A strategy overlap enumerates all seven regions of three sets, with one table row per member.
- Quadrant ties count as high, and coincident points keep separate identities.
- An invalid diagram (`EmptyGraph`, `DuplicateNode`, `UnknownNode`, `MissingRoot`, `GraphTooLarge`) answers a typed error naming the affected key, and a cycle's error in `tree`/`organisation`/`roadmap` lists a closed walk.

`perf.roc` ports the 13 `roc-native-windows` workloads, each with `max_growth: Linear`: ownership lanes, directed hand-offs, nested operations, and the working calendar over 4 to 64 hand-offs; the card families over 32 to 512 cards; decision labels up to 4,096.

## Tests

The modules' 40 `expect`s come with them (with `##` doc comments), plus negative `expect`s for cycles, missing roots, unknown endpoints, and disconnected graphs, and run in the gate's `test` stage. The gate's first run fetches `roc-graph-layout`, as it fetches `engine`. No spec is needed.

## Documentation

- `docs/data.adoc`, a new section "Diagrams" (reference): each constructor, `DiagramSchedule` types, how keys and labels differ, node/edge caps, error tags, and the fallback rule for unrouted edges.
- `docs/visualize.adoc` (how-to): `[#draw-a-diagram]` "Draw a diagram", ported from `roc-native-windows/docs/visual-reviews.adoc` ("Follow a relationship"), with `[specs=…]` / `[stage=…]` and `include::` from Harbourline once Harbourline lands.
- `docs/architecture.adoc`, "How it fits together" (reference): `roc-graph-layout` joins the list of packages the platform names, with the modules that import it.
- `docs/search-config.tsv`: `term` rows for `Diagrams` and `DiagramSchedule`.
- Release notes: "New module `Diagrams`: trees, graphs, swimlanes, sequences and roadmaps as `Viz.Plan`s", and "The platform now depends on roc-graph-layout 0.4.0."

## Examples

Harbourline (`examples/business-dashboard`) draws its flow and handoff diagrams with `Diagrams` from the same quarter's data as its plots. The `roc-native-windows` app uses the module in four source files (`Analytics`, `Order`, `Review`, and `Service`). The reader learns how nodes and edges are built from records and why each has a key apart from its label.

This issue writes the chart code of the diagram screens into the shell that "Add Harbourline, the one example that reads data from plots, maps and tables" builds. A diagram is shown through `Viz.view`, so the screens are written once "Show a Viz.Plan on a surface with Viz.view" has landed too. If the shell lands after both, the Harbourline issue writes the code. No app is added for diagrams alone.

## Decisions

- **Alias `roc-graph-layout` `0.4.0` as `graph:` in `platform/main.roc` and `platform/test.roc`**: Only the seven internal diagram modules import it, and `graph:` avoids visual confusion with the platform's exposed `Layout` module.
- **Accept the one-time `roc-graph-layout` fetch and measure build impact in `tests/cost/`**: Report any first-build and type-check cost in "Check that unused visualization modules add nothing to an app" (`21-visualization-cost.md`).

## Performance

- **What can grow:** Nodes (to 4,096), edges (to 16,384), labels, lanes and schedule days. A selection or a hover must not lay the graph out again, and the working calendar must not walk every day once per task.
- **Record:** `tests/star/diagrams/perf.roc` with the plan's `Linear` workloads and one at the caps. A capture of Harbourline's diagram screen once `Viz.view` shows it.
- **Expected cost:** One layout per change of nodes, edges or frame. Edge routing is bounded per edge by its step budget, so total routing grows with edges. The layout runs in a worker job, which draws the plan and answers with its picture. The plan itself stays in the job. A nudge of one card is a new layout in the job, and the page shows the last picture until it arrives.
- **Look for:** Every component laid out again when one label changed. Each routed edge testing every card, which is `nodes * edges` and which the `Linear` workloads must include to catch. Graph conversions that copy the node list per stage.
- **Queries:** `workers` for the layout job, `turns` and `allocations` for the page's part.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `platform/main.roc` and `platform/test.roc` pin `graph: ...roc-graph-layout/releases/download/0.4.0/...`, `THIRD_PARTY_LICENSES.md` and `sbom/composition.json` list it, and `blueprint run check -- pins` passes.
- [ ] `Diagrams` and `DiagramSchedule` (with `GanttTask`, `GanttDependency`, and `GregorianDate` `Workdays`) are exposed cleanly with no `Bool` flags in public props and typed `DiagramLayout.Error` variants for empty, cyclic, duplicate, dangling, invalid-bounds, and oversized (`> 4,096` nodes / `> 16,384` edges) inputs.
- [ ] Cyclic/disconnected graphs work in `directed`/`transitions`, cycles return closed walks in `tree`/`organisation`/`roadmap`, and unrouted edges fall back to `plan.rows` + `plan.issues`.
- [ ] `tests/star/diagrams/{correctness,perf}.roc` pass under `macos.roc star` / `blueprint run check -- star`, including Warshall oracle checks and all 13 `max_growth: Linear` workloads.
- [ ] All 40+ `expect`s (with `##` doc comments), `docs/data.adoc`, `docs/visualize.adoc`, `docs/architecture.adoc`, and `docs/search-config.tsv` are updated; `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- `roc-native-windows`: `platform/Diagrams.roc`, `platform/Diagram*.roc`, `platform/main.roc` (packages), `tests/star/diagrams/`, `THIRD_PARTY_LICENSES.md`, `docs/visual-reviews.adoc` ("Follow a relationship").
- roc-graph-layout 0.4.0: https://github.com/lukewilliamboswell/roc-graph-layout
