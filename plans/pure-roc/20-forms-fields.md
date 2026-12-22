---
title: Build Forms fields, masked input and wizards on AppKit controls
area: pure-roc
kind: feature
size: L
depends_on: ["Port the pure half of Forms: checks, masks, numbers, date ranges and undo", "Report the user's number and currency conventions to Format", "Take roc-signals engine 0.10.0 and own the platform's services", "Show a control's label beside it and make it the VoiceOver title", "Announce status changes to VoiceOver", "Add Ui.tooltip, Ui.link and a help button", "Align a form's labels and controls in columns with Ui.form_grid", "Report and set a text field's selection, and never write over marked text", "Add Ui.stepper and Ui.level_indicator", "Add Ui.date_picker and Ui.time_picker with roc-time's dates and times", "Add Ui.secure_field, Ui.search_field and Ui.combo_box", "Add Ui.token_field to edit a list of tokens in an NSTokenField", "Let an app move keyboard focus to a control", "Ask a question in a native alert with Ui.alert", "Let a window hear its close request, and hold quit while work is unsaved", "Declare an app's commands and menus with Ui.menu_bar", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Forms.roc, platform/FormsValidation.roc, platform/FormsMask.roc, platform/FormsNumber.roc, platform/FormsDateRange.roc, platform/FormsChoice.roc, platform/FormsHistory.roc, platform/test.roc, models/text_field.qnt, host/tests/TextFieldModelTests.swift, tests/star/forms, docs/ui.adoc, docs/data.adoc, examples/contacts, docs/controls.adoc, docs/search-config.tsv, examples/business-dashboard, tests/apps/builders]
---

An app can build a form the way a Mac user expects one: labels in a right-aligned column, a message under the field that is wrong, a number field that accepts `1.234,50` and steps with the arrow keys, a phone field that formats as it is typed, a date range with presets, and a guard that asks before unsaved work is closed. Today `Ui.form` is a vertical stack that submits on Return (`platform/Ui.roc`, `form`), a text field has a placeholder and no label or message (`platform/Ui.roc`, `text_field`), and there is no number, date, or token control. `roc-native-windows` `Forms` draws all of this with Fluent controls. Here each piece is the AppKit control another area adds, driven by the logic "Port the pure half of Forms: checks, masks, numbers, date ranges and undo" ported.

Each `Forms*` module in `roc-native-windows` keeps logic and fields in one file, and the fields land in the same seven files here. A date field's value is `roc-time`'s `GregorianDate` and a time's is a `ClockTime`, the types the pickers take; a range is `Forms.DateRange`.

## Proposed API

```roc
Forms := [].{
	...
	FieldProps(ctx) := {
		label : Str,
		feedback : Signal(ctx, Feedback) ?? Engine.const(Clear),
		requirement : [Optional, Required] ?? Optional,
		help : [NoHelp, Help(Str)] ?? NoHelp,
	}

	SectionProps := { title : Str, summary : Str ?? "", divider : [NoDivider, TopDivider] ?? NoDivider }

	NumberSelection := { value : NumberValue, text : Str, selection : Ui.TextRange }
	NumberFieldProps(ctx) := {
		label : Str,
		format : NumberFormat ?? Plain,
		locale : Format.LocaleInfo ?? Format.en_us,
		step : Dec ?? 1.0,
		min : [NoMin, Min(Dec)] ?? NoMin,
		max : [NoMax, Max(Dec)] ?? NoMax,
		on_change : HandlerOf(ctx, NumberSelection),
	}

	MaskedTextFieldProps(ctx) := {
		label : Str,
		pattern : MaskPattern,
		on_change : HandlerOf(ctx, Str),
		placeholder : Str ?? "",
	}

	DateRangeFieldProps(ctx) := {
		label : Str,
		range : Signal(ctx, DateRange),
		presets : List(DateRangePreset) ?? [Today, Last7Days, Last30Days, ThisMonth, QuarterToDate],
		on_change : HandlerOf(ctx, DateRange),
	}

	DateTimeFieldProps(ctx) := {
		label : Str,
		date : Signal(ctx, GregorianDate),
		time : Signal(ctx, ClockTime),
		on_date : HandlerOf(ctx, GregorianDate),
		on_time : HandlerOf(ctx, ClockTime),
	}

	## Options declared once: how to list them from the app's own data. The
	## worker keeps them folded for matching and ranks them for each key.
	Suggestions(data, k) :: { .. }.{
		registrations : Suggestions(data, k) -> List(Worker.Registration)
		suggest_field : Suggestions(data, k), Signal(ctx, data), { label : Str, query : Signal(ctx, Str), limit : U64 ?? 12, on_query : HandlerOf(ctx, Str), on_choose : HandlerOf(ctx, k) } -> Elem(ctx)
		combo_box : Suggestions(data, k), Signal(ctx, data), { label : Str, text : Signal(ctx, Str), on_change : HandlerOf(ctx, Str) } -> Elem(ctx)
	}
	suggestions : { name : Str, options : data -> List(LookupOption(k)) } -> Suggestions(data, k)

	## The fields for matches that the app's own task found.
	SuggestFieldProps(ctx, k) := {
		label : Str,
		query : Signal(ctx, Str),
		## The matches for `query`, best first, at most `limit`. A job ranks
		## them with `filter_options`, or the page does for a few of its own.
		matches : Signal(ctx, { query : Str, options : List(LookupOption(k)) }),
		limit : U64 ?? 12,
		on_query : HandlerOf(ctx, Str),
		on_choose : HandlerOf(ctx, k),
	}

	ComboBoxProps(ctx, k) := {
		label : Str,
		text : Signal(ctx, Str),
		matches : Signal(ctx, { query : Str, options : List(LookupOption(k)) }),
		limit : U64 ?? 12,
		## Each edit of the text, which asks for new matches.
		on_change : HandlerOf(ctx, Str),
	}

	TokenFieldProps(ctx) := {
		label : Str,
		tokens : Signal(ctx, List(Str)),
		suggestions : Signal(ctx, List(Str)) ?? Engine.const([]),
		max_tokens : U64 ?? 20,
		on_change : HandlerOf(ctx, List(Str)),
		on_typing : [Ignored, Handled(HandlerOf(ctx, Str))] ?? Ignored,
	}

	UnsavedGuardProps(ctx) := {
		dirty : Signal(ctx, [Clean, Dirty]),
		prompt : Str ?? "Save changes before closing?",
		on_save : Handler(ctx),
		on_discard : Handler(ctx),
	}

	WizardPage(ctx) := {
		title : Str,
		can_advance : Signal(ctx, [ValidStep, InvalidStep(List(FieldError))]),
		body : Elem(ctx),
	}

	WizardProps(ctx) := {
		step : Signal(ctx, U64),
		pages : List(WizardPage(ctx)),
		on_step : HandlerOf(ctx, U64),
		on_finish : Handler(ctx),
		on_cancel : [NoCancel, Cancel(Handler(ctx))] ?? NoCancel,
	}

	## A control with its label and its message. In a `Ui.form_grid` the
	## label sits in the leading column, right-aligned, as System Settings
	## lays a form out.
	field : FieldProps(ctx), Elem(ctx) -> Elem(ctx)
	section : SectionProps, List(Elem(ctx)) -> Elem(ctx)

	number_field : Signal(ctx, NumberSelection), NumberFieldProps(ctx) -> Elem(ctx)
	masked_text_field : Signal(ctx, Str), MaskedTextFieldProps(ctx) -> Elem(ctx)
	date_range_field : DateRangeFieldProps(ctx) -> Elem(ctx)
	date_time_field : DateTimeFieldProps(ctx) -> Elem(ctx)
	suggest_field : SuggestFieldProps(ctx, k) -> Elem(ctx)
	combo_box : ComboBoxProps(ctx, k) -> Elem(ctx)
	token_field : TokenFieldProps(ctx) -> Elem(ctx)

	## Move keyboard focus to the first field the last submit found invalid.
	focus_first_invalid : Signal(ctx, FormMeta) -> Elem(ctx)

	## Mark the window as edited and ask before it closes with unsaved work.
	unsaved_guard : UnsavedGuardProps(ctx) -> Elem(ctx)

	wizard : WizardProps(ctx) -> Elem(ctx)
}
```

```roc
depots = Forms.suggestions({ name: "example.org/depots", options: |names| names.map(|name| { key: name, label: name }) })

depots.suggest_field(depot_names, { label: "Depot", query, on_query: set_query, on_choose: choose })
```

```roc
Ui.form_grid({}, [
	Forms.field({ label: "Name", requirement: Required, feedback: meta.map(|m| Forms.visible_feedback(m, { mode: OnBlur, check: checks.name, field: "name" })) }, Ui.text_field(draft_name, { on_input: set_name })),
	Forms.field({ label: "Amount" }, Forms.number_field(amount, { format: Currency, locale, on_change: set_amount })),
])
```

What keeps its `roc-native-windows` shape: `field` and `section`; `Feedback`; `masked_text_field` over `reconcile_mask_edit`; `number_field` bounds and stepping; `date_range_field` with presets; token rules; and wizard pages.

What changes for macOS, and why:

- Ranking is always in a job. For options that the page has, `Forms.suggestions` declares it, as `Charts.chart` declares a chart. The data crosses when it changes and not for each key, up to 64 KiB. For more, a task of the app's own holds the options, and the field takes its matches. Either way a keystroke costs the page the rows of the menu. The field shows the matches of an older query until the new ones arrive, and drops matches whose `query` is older than those shown.
- Names follow AppKit's: `number_box` is `number_field`, `auto_suggest_box` is `suggest_field`, `searchable_combo_box` is `combo_box`, `tag_picker` is `token_field`, and the pickers are fields.
- `form_grid` and `label_placement` go: forms use `Ui.form_grid`, whose label column is right-aligned beside fields.
- `number_field` pairs `Ui.caret_field` with `Ui.stepper`. Roc parses and formats through `Forms.parse_number` and `Format.LocaleInfo` so specs give identical results regardless of machine region; Up and Down step the value.
- Date fields wrap `Ui.date_picker`, and presets sit in a pull-down beside them (`roc-native-windows/platform/FormsDateRange.roc:264-1124` draws an 860-line custom calendar that AppKit replaces).
- `token_field` wraps `Ui.token_field` (`controls/13`), enforcing `max_tokens` and `O(N)` deduplication via `Set` on `on_change`; `combo_box` wraps `Ui.combo_box`.
- `undo_accelerators` goes: Undo and Redo are Edit menu items declared with `Ui.menu_bar` and wired to the app's `UndoStack`.
- `dirty_guard` and `unsaved_changes_dialog` become `unsaved_guard`: it marks the window edited (`Clean`/`Dirty`), listens to close requests, and opens a native `Ui.alert` with Save, Don't Save, and Cancel.
- `stepper` (numbered badge bar above a wizard) is dropped; `wizard` renders the current page with Go Back and Continue/Finish buttons, validating the step's `Check` via `Forms.wizard_next_step`, marking `FormMeta` submitted to reveal all field errors at once, and focusing the first invalid field with `focus_first_invalid`.
- All 30 `Bool` props across the six submodules become closed tag unions (`[Optional, Required]`, `[Clean, Dirty]`, `[Shown, Hidden]`, etc.).

## Host work

This issue adds no new Swift control. Each field composes controls added by upstream milestones:

- `field` uses "Show a control's label beside it and make it the VoiceOver title", renders its feedback below in secondary label or red colour, announces updates via "Announce status changes to VoiceOver", and renders `help` with `Ui.tooltip` / help button.
- `masked_text_field` builds directly on `Ui.caret_field` (`controls/12-text-field-selection-and-marked-text.md`):
  - The host (`host/elements/TextEditing.swift`) reports `(text, selection)` in Unicode scalars via `on_edit` only when `hasMarkedText()` is false, and defers writes (`waiting`) while IME composition (Japanese, Korean, dead keys) is active.
  - `reconcile_mask_edit` computes the formatted string and target scalar caret; `Ui.caret_field` clamps `TextRange` to `[0, scalar_len]`, moves offsets inside composed character sequences cleanly, and clears AppKit's editor undo manager (`removeAllActions()`) only when Roc rewrote the text.
- `focus_first_invalid` uses "Let an app move keyboard focus to a control"; `host/app/Host.swift` / `host/window/Keys.swift` already makes a referenced view first responder on focus commands.
- `token_field` builds on `Ui.token_field` (`controls/13`).

Everything runs on the main thread, inside the turn of the event that caused it.

## Modelling

Quint: this issue adds no host state of its own. The interleaving it relies on, a value written back to a text field while the user is composing marked text or moving the selection, is covered by `models/text_field.qnt` (`controls/12`), to which this issue adds one witness: an edit, the mask's reformatted value and caret, and a second keystroke, leaving the caret immediately after the typed digit.

roc-star: `tests/star/forms/correctness.roc` gains the field glue logic:

- A `Model` machine of the number field's draft (`typed(text)`, `stepped(n)`, `blurred`, `valueSet(v)`): on blur the field shows `format_number` of the committed value or retains the draft with an error, never a mix; a stepped value stays inside `[min, max]`; an external `valueSet` replaces a clean draft and never a dirty one.
- A `Model` machine of the unsaved guard (`edited`, `saved`, `closeRequested`, `answered(Save | DontSave | Cancel)`): the window closes only when `Clean`, after `Save` succeeds, or after `DontSave`; `Cancel` keeps it open and `Dirty`; at most one alert opens at once.
- Token rules under paste: pasted tokens append after existing tokens without duplicates in `O(N)` via `Set`, capped at `max_tokens`.
- Wizard step validation: clicking Continue on an `InvalidStep` preserves all aggregated `FieldError`s and prevents advancing until every field on the step is valid.

`perf.roc`: a keystroke in `suggest_field` is `Constant` in the options its job holds; a keystroke in `masked_text_field` is `Linear` in string length; deduplicating `n` pasted tokens is `Linear`.

## Tests

`tests/apps/builders` gains a form with one of each field, driven by specs:

- `(fill (text-field "Phone") "0412345678")` shows `0412 345 678`; typing in the middle keeps the caret after the typed digit; `(compose ...)` followed by an update preserves Japanese/Korean marked text until `(commit ...)`.
- Submitting with two empty required fields shows both error messages simultaneously and focuses the first.
- `(fill (text-field "Amount") "1.234,50")` under `(locale "de-DE")` commits `1234.50`; Up steps it to `1235.50`.
- Choosing the "Last quarter" preset sets both dates.
- Typing "jsm" in the suggest field lists "Jane Smith" first.
- Closing the window after an edit shows the alert; Cancel keeps the window; Don't Save closes it.
- Wizard Continue blocks on an invalid step showing aggregated errors and advances once valid.
- `(expect-accessible (text-field "Name") :label "Name" :help "Enter a name")` after a failed submit.

## Documentation

- `docs/data.adoc`, "Forms" (reference): each field, its props and defaults, AppKit backing controls, IME/caret rules, `unsaved_guard`, and `wizard`.
- `docs/controls.adoc`: `[#build-a-form]` "Build a form" (`// spec:` and `include::` from Contacts' editor), covering `Ui.form_grid`, `ValidationMode`, IME-safe masked input, bounded Undo/Redo via `Ui.menu_bar`, and `unsaved_guard` with a Mermaid state diagram (clean, edited, asking, saved/discarded).
- `docs/ui.adoc`, "Builders" (reference): links to "Forms" beside the controls a field wraps.
- `docs/search-config.tsv`: `term` rows for `Forms` field builders.
- Release note: "`Forms` fields: `field`, `section`, `number_field`, `masked_text_field`, date fields, `suggest_field`, `combo_box`, `token_field`, `unsaved_guard` and `wizard`."

## Examples

- Contacts (`examples/contacts`) gets the editor planned in "Polish contacts into an address book", built from these fields: validated name and email, masked phone number over `Ui.caret_field`, tags in `token_field`, Undo and Redo in `Ui.menu_bar` wired to `UndoStack`, and `unsaved_guard` before discarding changes.
- Harbourline (`examples/business-dashboard`) gets its "Propose an investment" form: currency amount, date picker, and category combo box, whose categories are declared with `Forms.suggestions`. This issue writes the form into Harbourline's shell (or covers it in `tests/apps/builders` if the shell lands later).

## Decisions

- **Port `wizard` as Go Back / Continue pages driven by `Forms.wizard_next_step`**: Keep the UI minimal without a WinUI numbered step header while retaining multi-step validation and error aggregation.
- **Parse and format `number_field` in pure Roc rather than host `NumberFormatter`**: Pure Roc parsing supports expressions, emits typed `NumberParseError` tags, and produces identical results across specs regardless of machine locale.

## Performance

- **What can grow:** Fields in a form, options in a suggest or combo field, tokens and wizard pages. A keystroke in one field must not update another field, and hidden wizard pages must cost nothing.
- **Record:** The form specs of `tests/apps/builders` and Contacts' editor, and a scenario in `bench/app` with 5, 50 and 200 fields, and one with 100, 1,000 and 10,000 suggest options. `tests/star/forms/perf.roc` as the plan says.
- **Expected cost:** A keystroke is one turn, one text write at most, and `attr-apply` only for the field and its message: the same at all three form sizes, with `view-create = 0`. A `layout-pass` happens only when a message appears or goes. A masked keystroke is linear in that field's length. A keystroke in a suggest field is one question and one answer of at most `limit` matches, the same on the page at 100 and at 10,000 options. The ranking is in the job. The options cross once for each change. They have text, so with Roc 0.1.0 a list of them is quadratic to encode (roc-lang/roc#13667): `Forms.suggestions` is for a few hundred, and the scenario records 300. The 10,000 options are those of a task that loads them.
- **Look for:** `visible_feedback` recomputed for every field because all read one `FormMeta` or draft record. A combo box given its whole option list again while its text changes. A VoiceOver announcement or tooltip set again with the same text.
- **Queries:** `turns`, `syncs` and `allocations` per keystroke, `workers` for the ranking, `input_latency` for typing.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `Forms.suggestions` gives a suggest field and a combo box from the page's own data with no task of the author's.
- [ ] `Forms` fields (`field`, `section`, `number_field`, `masked_text_field`, `date_range_field`, `date_time_field`, `suggest_field`, `combo_box`, `token_field`, `focus_first_invalid`, `unsaved_guard`, `wizard`) are exposed with complete prop types and zero `Bool` flags.
- [ ] `masked_text_field` composes `Ui.caret_field` cleanly across IME composition (`models/text_field.qnt` witness passes in `host/tests/TextFieldModelTests.swift`), Unicode-scalar caret reconciliation, and AppKit undo-manager reset on rewrites.
- [ ] `wizard` aggregates all `FieldError`s per step and focuses the first invalid field; `token_field` deduplicates in `O(N)` up to `max_tokens`; `UndoStack` wires through `Ui.menu_bar` Edit commands.
- [ ] `tests/star/forms/{correctness,perf}.roc` pass under `macos.roc star` (`number_field` and `unsaved_guard` `Model`s, token paste, `Constant` suggest, `Linear` mask/token deduplication).
- [ ] `tests/apps/builders`, `examples/contacts`, `examples/business-dashboard`, `docs/data.adoc`, `docs/controls.adoc`, `docs/ui.adoc`, and `docs/search-config.tsv` are updated; `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- `roc-native-windows`: `platform/Forms.roc`, `platform/Forms*.roc`, `docs/guide-forms-and-formatting.adoc` ("Label fields and show feedback", "Choose specialized inputs, wizards, and undo history"), `examples/device-configurator`.
- https://developer.apple.com/documentation/appkit/nsgridview
- https://developer.apple.com/documentation/appkit/nsstepper
- https://developer.apple.com/documentation/appkit/nsdatepicker
- https://developer.apple.com/documentation/appkit/nstokenfield
- https://developer.apple.com/documentation/appkit/nscombobox
