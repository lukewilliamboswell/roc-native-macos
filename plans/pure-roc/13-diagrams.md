---
title: Port Diagrams and add the roc-graph-layout package
area: pure-roc
kind: feature
size: L
depends_on: ["Port the Viz plan model, ChartCore and SVG export", "Name packages in the platform and document how an app uses one", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Diagrams.roc, platform/DiagramBounds.roc, platform/DiagramState.roc, platform/DiagramStrategy.roc, platform/DiagramLayout.roc, platform/DiagramSchedule.roc, platform/DiagramGraph.roc, platform/main.roc, platform/test.roc, tests/star/diagrams, THIRD_PARTY_LICENSES.md, sbom/composition.json, docs/data.adoc, examples/business-dashboard, docs/visualize.adoc, docs/architecture.adoc]
---

An app can lay out a tree, an organisation chart, a directed graph with routed edges, swimlanes, a sequence diagram, a state machine or a project roadmap from business keys and relationships, and get a `Viz.Plan` back. Today the platform has no layout code beyond AppKit's own for views. The seven modules are copies of the Windows platform's, 3,470 lines of pure Roc there, and sharing them between the two platforms is later work. `DiagramGraph` and `DiagramLayout` call roc-graph-layout 0.4.0 for layered, force-directed and tree placement and edge routing (`platform/DiagramGraph.roc:3-6` there), so the platform names that package, as Windows' does.

## Proposed API

```roc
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
plan = Diagrams.tree({ title: "Support escalation", root: "tier-1", nodes })?
```

Names and props are Windows' (`platform/Diagrams.roc:42-737` there). Three things change:

- Windows `Diagrams` imports `Charts` for two record types, `GanttTask` and `GanttDependency` (`platform/Diagrams.roc:674`, `platform/Charts.roc:1282-1300` there). A planner should not need the canvas charts, so the two types are defined in `DiagramSchedule`, and `Charts` takes them from there. `GanttTask.milestone : Bool` becomes `kind : [Task, Milestone]`.
- A working calendar's closed days are dates. Windows writes `Workdays({ closed_days : List(I64) })`, where each number is any Unix millisecond inside the day in UTC (`platform/DiagramSchedule.roc:11-12` there). Here it is `Workdays({ closed_days : List(GregorianDate) })`, and the weekend test is roc-time's `GregorianDate.weekday`. A task's `start_ms` and `end_ms` stay instants in Unix milliseconds, as every chart's time axis holds them.
- Inks replace tokens, as in the plan model.

## Host work

None in Swift. The platform root gains a package:

- `platform/main.roc` gains roc-graph-layout 0.4.0, the content-addressed bundle Windows names in its own `platform/main.roc:17-20`, beside the engine and roc-time.
- The compiler fetches the package when an app builds. `macos.roc build` still only writes files and runs `roc`, so the tool keeps building from Linux and Windows.
- `THIRD_PARTY_LICENSES.md` lists it beside the engine (`THIRD_PARTY_LICENSES.md:24-31`); roc-graph-layout is under UPL 1.0. `sbom/composition.json` gains its entry with the same basis as the engine's (`sbom/composition.json:88`). The `pins` stage fails when either is missing.
- No app names the package: no builder takes or answers one of its values, so it stays inside the seven modules.

The package shorthand `layout` and the platform's `Layout` module are different names to the compiler, but an author reading `layout.Layered` beside `Layout.Scroll` could confuse them. See the open questions.

## Modelling

Quint: this issue adds no host state, so it adds no model.

roc-star: `tests/star/diagrams/`, a port of Windows' `correctness.roc` (541 lines) and `perf.roc` (208 lines). `platform/test.roc` names the `layout` package as Windows' does.

`correctness.roc` holds these properties, each from the Windows suite:

- Every business key shown on a mark has a row in the plan's table. The table may hold more keys when a route or label could not be drawn.
- Graph analysis agrees with an independent oracle: reachability, traces and strongly connected components are checked against Warshall's transitive closure on generated four-vertex graphs, which cover branching paths, disjoint cycles and self-loops.
- No routed edge segment crosses the interior of an unrelated card. A router that gives up on an edge moves it to the table and reports it.
- Cards lie inside the drawing's bounds, and a nested group contains its members.
- Queue summaries tie equal observations, and a missing item has no measured wait.
- The working calendar counts weekends before 1970 and duplicate holiday closures once, and a closure on a weekend changes nothing.
- A state history generated as a legal stream replays without error, and repeated retries keep their identity.
- Folding either branch of a hierarchy with repeated labels keeps both department heads and one reporting link.
- A strategy overlap enumerates all seven regions of three sets, with one table row per member.
- Quadrant ties count as high, and coincident points keep separate identities.
- An invalid diagram answers a typed error that names the affected key, and a cycle's error lists a closed walk.

`perf.roc` ports the 13 Windows workloads, each with `max_growth: Linear`: ownership lanes, directed hand-offs, nested operations and the working calendar over 4 to 64 hand-offs; the card families over 32 to 512 cards; decision labels up to 4,096. Edge routing is where a layout turns quadratic, and these limits are what guard it.

## Tests

The modules' 40 `expect`s come with them and run in the gate's `test` stage. The gate's first run fetches the layout package, as it fetches the engine. No spec is needed.

## Documentation

- `docs/data.adoc`, a new section "Diagrams" (reference): each constructor, how keys and labels differ, what the error tags mean, and that an edge with no route appears in the table and in `issues`.
- `docs/visualize.adoc` (how-to): "Draw a diagram", after Windows' "Follow a relationship": which constructor suits which relationship.
- `docs/architecture.adoc`, "How it fits together" (reference): roc-graph-layout joins the list of packages the platform names, with the modules that import it.
- Release notes: "New module `Diagrams`: trees, graphs, swimlanes, sequences and roadmaps as `Viz.Plan`s", and "The platform now depends on roc-graph-layout 0.4.0."

## Examples

Harbourline (`examples/business-dashboard`) draws its flow and handoff diagrams with `Diagrams`, from the same quarter's data as its plots. The Windows app uses the module in four source files (`Analytics`, `Order`, `Review` and `Service`). The reader learns how nodes and edges are built from records and why each has a key apart from its label.

This issue writes the chart code of the diagram screens into the shell that "Add Harbourline, the one example that reads data from plots, maps and tables" builds. A diagram is shown through `Viz.view`, so the screens are written once "Show a Viz.Plan on a surface with Viz.view" has landed too. If the shell lands after both, the Harbourline issue writes the code. No app is added for diagrams alone.

## Open questions

- Should the package shorthand be `layout`, as on Windows, or `graph`? Recommendation: `graph`. This platform already exposes a `Layout` module from the engine, and only the seven diagram modules ever write the shorthand, so the rename costs nothing outside them.
- The package adds a download to every app's first build, whether or not the app draws a diagram. Recommendation: accept it, and report the first-build time in "Check that unused visualization modules add nothing to an app".

## References

- Windows: `platform/Diagrams.roc`, `platform/Diagram*.roc`, `platform/main.roc` (packages), `tests/star/diagrams/`, `THIRD_PARTY_LICENSES.md`, `docs/visual-reviews.adoc` ("Follow a relationship").
- roc-graph-layout 0.4.0: https://github.com/lukewilliamboswell/roc-graph-layout
