app [grants, main] { pf: platform "../../../../platform/main.roc" }

import pf.Engine exposing [Elem]
import pf.Grants
import pf.Ui

grants = Grants.use([Grants.http({ origins: ["http://127.0.0.1:9"] })])
expect Grants.check(grants) == Ok({})

main : Engine.Program(_)
main = Engine.program_store(
	{ session_keys: ["draft"], env_vars: ["MACOS_FIXTURE_FLAG", "macos_fixture_flag", "MACOS_FIXTURE_é", "MACOS_FIXTURE_e\u(0301)"] },
	|_boot| store,
	view,
)

store = Engine.store(
	SpecEffects,
	{
		started: Engine.cell(Bool.False),
		http: Engine.cell("HTTP is idle"),
		timer: Engine.cell("Timer is idle"),
		save: Engine.cell(Bool.False),
	}.Engine.Cells,
)

# TODO: Remove this annotation with the first Roc release after 0.1.0. See
# "A top-level value with an open type" in UPSTREAM_COMPILER_BUGS.md.
cells : {
	started : Engine.Cell(_, Bool),
	http : Engine.Cell(_, Str),
	timer : Engine.Cell(_, Str),
	save : Engine.Cell(_, Bool),
}
cells = store.cells()

view : Engine.Boot -> Elem(Engine.StoreRoot(_))
view = |boot| {
	draft = Engine.boot_session(boot, "draft") ?? "No draft"
	mounted = boot.now_ms
	env_text = |key| match Engine.boot_env(boot, key) {
		Ok("") => "empty"
		Ok(value) => value
		Err(Missing) => "missing"
	}
	started = cells.started.signal()
	Ui.vstack(
		{},
		[
			Ui.text(Engine.const(draft), {}),
			Ui.text(Engine.const("Mounted at ${mounted.to_str()}"), {}),
			Ui.text(Engine.const("Uppercase: ${env_text("MACOS_FIXTURE_FLAG")}"), {}),
			Ui.text(Engine.const("Lowercase: ${env_text("macos_fixture_flag")}"), {}),
			Ui.text(Engine.const("Composed: ${env_text("MACOS_FIXTURE_é")}"), {}),
			Ui.text(Engine.const("Decomposed: ${env_text("MACOS_FIXTURE_e\u(0301)")}"), {}),
			Ui.text(Engine.const("Undeclared: ${env_text("MACOS_FIXTURE_UNDECLARED")}"), {}),
			Ui.button("Change draft", { on_press: Engine.handle(|_| [cells.save.set(Bool.True)]) }),
			Ui.button("Start effects", { on_press: Engine.handle(|_| [cells.started.set(Bool.True)]) }),
			Ui.text(cells.http.signal(), {}),
			Ui.text(cells.timer.signal(), {}),
			# Only the live-HTTP spec reaches the loopback interface. Neither spec depends on a server.
			Engine.watch_latest(started, |on| if (on) [Engine.http({ url: "http://127.0.0.1:9/local-only" })] else [], Engine.react(|_, _| [cells.http.set("HTTP answered")])),
			Engine.watch_latest(
				started,
				|on| if (on) [Engine.timer(50)] else [],
				Engine.react(
					|_, result| match result {
						Ok(at) if at > 1_000_000_000_000 => [cells.timer.set("Timer answered on the real clock")]
						Ok(at) => [cells.timer.set("Timer answered at ${at.to_str()}")]
						_ => [cells.timer.set("Timer answered without a timestamp")]
					},
				),
			),
			Engine.watch_changes(
				cells.save.signal(),
				|save| if (save) [Engine.command(Engine.storage_set(Session, { key: "draft", value: "Updated draft" }))] else [],
				Engine.ignore({}),
			),
		],
	)
}
