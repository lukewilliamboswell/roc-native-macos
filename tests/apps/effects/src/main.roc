app [grants, main] { pf: platform "../../../../platform/main.roc" }

import pf.App
import pf.Clock
import pf.Grants
import pf.Http
import pf.Storage
import pf.Tea
import pf.TeaUi as Ui

grants = Grants.use([Grants.http({ origins: ["http://127.0.0.1:9"] })])
expect Grants.check(grants) == Ok({})

main : Tea.Program(Model, Msg)
main = Tea.program_boot(
	{ storage_keys: ["effects-page"], session_keys: ["draft"], env_vars: ["MACOS_FIXTURE_FLAG", "macos_fixture_flag", "MACOS_FIXTURE_é", "MACOS_FIXTURE_e\u(0301)"] },
	{ init, update, view, subscriptions: |_| Tea.no_sub() },
)

Model : {
	retained_page : Bool,
	in_detail : Bool,
	result : Str,
	notes : Str,
	draft : Str,
	mounted : I64,
	env_upper : Str,
	env_lower : Str,
	env_composed : Str,
	env_decomposed : Str,
	env_undeclared : Str,
	started : Bool,
	http : Str,
	timer : Str,
}

Msg : [
	ShowDetail(Bool),
	RefreshResult,
	EditNotes(Str),
	ChangeDraft,
	StartEffects,
	HttpDone(Try(Http.Response, Http.HttpFailure)),
	TimerDone(Try(I64, [Refused, Unavailable])),
]

env_text : App.Boot, Str -> Str
env_text = |boot, key| match App.boot_env(boot, key) {
	Ok("") => "empty"
	Ok(value) => value
	Err(Missing) => "missing"
}

init : App.Boot -> (Model, Tea.Cmd(Msg))
init = |boot| (
	{
		retained_page: App.boot_storage(boot, "effects-page") == Ok("retained-stacks"),
		in_detail: Bool.False,
		result: "First result",
		notes: "",
		draft: App.boot_session(boot, "draft") ?? "No draft",
		mounted: boot.now_ms,
		env_upper: env_text(boot, "MACOS_FIXTURE_FLAG"),
		env_lower: env_text(boot, "macos_fixture_flag"),
		env_composed: env_text(boot, "MACOS_FIXTURE_é"),
		env_decomposed: env_text(boot, "MACOS_FIXTURE_e\u(0301)"),
		env_undeclared: env_text(boot, "MACOS_FIXTURE_UNDECLARED"),
		started: Bool.False,
		http: "HTTP is idle",
		timer: "Timer is idle",
	},
	Tea.none(),
)

update : Model, Msg -> (Model, Tea.Cmd(Msg))
update = |model, msg| match msg {
	ShowDetail(in_detail) => ({ ..model, in_detail }, Tea.none())
	RefreshResult => ({ ..model, result: "Refreshed result" }, Tea.none())
	EditNotes(notes) => ({ ..model, notes }, Tea.none())
	ChangeDraft => (model, Tea.exec(Storage.set(Session, { key: "draft", value: "Updated draft" })))
	StartEffects =>
		if model.started {
			(model, Tea.none())
		} else {
			# Only the live-HTTP spec reaches the loopback interface. Neither spec depends on a server.
			(
				{ ..model, started: Bool.True },
				Tea.batch([
					Tea.latest("http", Http.http({ url: "http://127.0.0.1:9/local-only" }), |res| HttpDone(res)),
					Tea.latest("timer", Clock.timer(50), |res| TimerDone(res)),
				]),
			)
		}
	HttpDone(_) => ({ ..model, http: "HTTP answered" }, Tea.none())
	TimerDone(result) => (
		{
			..model,
			timer: match result {
				Ok(at) if at > 1_000_000_000_000 => "Timer answered on the real clock"
				Ok(at) => "Timer answered at ${at.to_str()}"
				_ => "Timer answered without a timestamp"
			},
		},
		Tea.none(),
	)
}

view : Model -> Tea.View(Msg)
view = |model| if model.retained_page {
	retained_stacks(model)
} else {
	Ui.vstack(
		{},
		[
			Ui.text(model.draft, {}),
			Ui.text("Mounted at ${model.mounted.to_str()}", {}),
			Ui.text("Uppercase: ${model.env_upper}", {}),
			Ui.text("Lowercase: ${model.env_lower}", {}),
			Ui.text("Composed: ${model.env_composed}", {}),
			Ui.text("Decomposed: ${model.env_decomposed}", {}),
			Ui.text("Undeclared: ${model.env_undeclared}", {}),
			Ui.button("Change draft", { on_press: ChangeDraft }),
			Ui.button("Start effects", { on_press: StartEffects }),
			Ui.text(model.http, {}),
			Ui.text(model.timer, {}),
		],
	)
}

retained_stacks : Model -> Tea.View(Msg)
retained_stacks = |model| Ui.vstack(
	{ align: Leading, width: Fill, padding: All(16) },
	[
		Ui.button("Open details", { on_press: ShowDetail(Bool.True) }),
		Tea.keyed(
			"overview",
			Ui.vstack(
				{
					align: Fill,
					width: Fill,
					visibility: if model.in_detail {
						Hidden
					} else {
						Visible
					},
				},
				[
					Ui.text_field(model.notes, { label: "Notes", on_input: |notes| EditNotes(notes) }),
					Ui.text(model.result, {}),
					Ui.scroll(
						{ height: Fixed(100) },
						Ui.box({ height: Fixed(400) }, Ui.text("Results", {})),
					),
				],
			),
		),
		Tea.keyed(
			"detail",
			Ui.hstack(
				{
					visibility: if model.in_detail {
						Visible
					} else {
						Hidden
					},
				},
				[
					Ui.button("Back", { on_press: ShowDetail(Bool.False) }),
					Ui.button("Refresh result", { on_press: RefreshResult }),
				],
			),
		),
		Ui.shortcut([Ui.plain_key("Escape")], { on_key: ShowDetail(Bool.False) }),
	],
)
