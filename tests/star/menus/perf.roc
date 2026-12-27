app [target] {
	pf: "../../../build/star/platform/test.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import pf.Engine
import pf.Ui
import star.Bench
import star.Star

sizes = [64, 128, 256, 512, 1024, 2048]

# TODO(omitted-signals)
target = Star.suite([
	Bench.workload({
		name: "toolbar mount",
		cases: [16, 32, 64, 128, 256, 512],
		setup: |size| List.repeat("Item", size).map_with_index(|title, index| { title, key: index.to_str() }),
		run: |items| Engine.mounts(
			Engine.program(
				|| Ui.toolbar(
					{ style: Unified },
					items.map(|item| Ui.toolbar_button({ title: Engine.const(item.title), enabled: Engine.const(Bool.True), on_run: Engine.handle(|_| []) }, { key: item.key })),
				),
			),
		),
		max_growth: Linear,
	}),
	Bench.workload({
		name: "static menu mount",
		cases: sizes,
		setup: |size| List.repeat("Item", size),
		run: |titles| Engine.mounts(Engine.program(|| Ui.menu_bar({}, [Ui.menu("Tools", titles.map(|title| action(Engine.const(title))))]))),
		max_growth: Linear,
	}),
	Bench.workload({
		name: "dynamic menu mount",
		cases: sizes,
		setup: |size| List.repeat("Item", size).map_with_index(|title, id| { title, id: id.to_str() }),
		run: |items| Engine.mounts(
			Engine.program(
				|| Ui.menu_bar(
					{},
					[
						Ui.menu(
							"Tools",
							[
								Engine.each(Engine.const(Engine.Rows.distinct(items, |item| item.id)), |row| action(row.item().map(|item| item.title))),
							],
						),
					],
				),
			),
		),
		max_growth: Linear,
	}),
])

action : Engine.Signal(ctx, Str) -> Engine.Elem(ctx)
	where [ctx.store : () -> Engine.Reach(ctx, st)]
action = |title| Ui.menu_action({ title, enabled: Engine.const(Bool.True), on_run: Engine.handle(|_| []) })
