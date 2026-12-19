---
title: Build Forms fields, masked input and wizards on AppKit controls
area: pure-roc
kind: feature
size: L
depends_on: ["Port the pure half of Forms: checks, masks, numbers, date ranges and undo", "Report the user's number and currency conventions to Format", "Take roc-signals engine 0.10.0 and own the platform's services", "Show a control's label beside it and make it the VoiceOver title", "Announce status changes to VoiceOver", "Add Ui.tooltip, Ui.link and a help button", "Align a form's labels and controls in columns with Ui.form_grid", "Report and set a text field's selection, and never write over marked text", "Add Ui.stepper and Ui.level_indicator", "Add Ui.date_picker and Ui.time_picker with roc-time's dates and times", "Add Ui.secure_field, Ui.search_field and Ui.combo_box", "Add Ui.token_field to edit a list of tokens in an NSTokenField", "Let an app move keyboard focus to a control", "Ask a question in a native alert with Ui.alert", "Let a window hear its close request, and hold quit while work is unsaved", "Declare an app's commands and menus with Ui.menu_bar", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Forms.roc, platform/FormsValidation.roc, platform/FormsMask.roc, platform/FormsNumber.roc, platform/FormsDateRange.roc, platform/FormsChoice.roc, platform/FormsHistory.roc, platform/test.roc, tests/star/forms, docs/ui.adoc, docs/data.adoc, examples/contacts, docs/controls.adoc, examples/business-dashboard, tests/apps/builders]
---

An app can build a form the way a Mac user expects one: labels in a right-aligned column, a message under the field that is wrong, a number field that accepts `1.234,50` and steps with the arrow keys, a phone field that formats as it is typed, a date range with presets, and a guard that asks before unsaved work is closed. Today `Ui.form` is a vertical stack that submits on Return (`platform/Ui.roc:220-243`), a text field has a placeholder and no label or message (`platform/Ui.roc:475-487`), and there is no number, date or token control. Windows `Forms` draws all of this with Fluent controls. Here each piece is the AppKit control another area adds, driven by the logic the previous issue ported.

Each `Forms*` module on Windows is logic and fields in one file, and the fields land in the same seven files as the logic. A date field's value is roc-time's `GregorianDate` and a time's is a `ClockTime`, the types the pickers take; a range is the `DateRange` of the logic issue.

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
	token_field : TokenFieldProps(ctx, k) -> Elem(ctx)

	## Move keyboard focus to the first field the last submit found invalid.
	focus_first_invalid : Signal(ctx, FormMeta) -> Elem(ctx)

	## Mark the window as edited and ask before it closes with unsaved work.
	unsaved_guard : UnsavedGuardProps(ctx) -> Elem(ctx)

	wizard : WizardProps(ctx) -> Elem(ctx)
}
```

```roc
Ui.form_grid({}, [
	Forms.field({ label: "Name", requirement: Required, feedback: meta.map(|m| Forms.visible_feedback(m, OnBlur, checks.name, "name")) }, Ui.text_field(draft_name, { on_input: set_name })),
	Forms.field({ label: "Amount" }, Forms.number_field(amount, { format: Currency, locale, on_change: set_amount })),
])
```

What keeps its Windows shape: `field` and `section`; the `Feedback` tag; `masked_text_field` over `reconcile_mask_edit`; the number field's bounds and stepping; the date range field with its presets; the token rules; the wizard's pages.

What changes for the Mac, and why:

- Names follow AppKit's: `number_box` is `number_field`, `auto_suggest_box` is `suggest_field`, `searchable_combo_box` is `combo_box`, `tag_picker` is `token_field`, the pickers are fields. Windows' names are WinUI's.
- `form_grid` and `label_placement` go: a form is laid out with `Ui.form_grid`, whose label column is right-aligned. Labels above their fields are a Windows default, and Mac forms put them beside.
- `number_field` is a text field with an `NSStepper` beside it. Roc parses and formats, through `Forms.parse_number` and the user's `Format.LocaleInfo`, so a spec's result doesn't depend on the machine's region. Up and Down step it, as on Windows.
- The date fields are `NSDatePicker`s, and presets are a pull-down beside them. Windows draws its own two-month calendar (`platform/FormsDateRange.roc:264-1124` there), which is about 860 lines this port does not need.
- `token_field` is `NSTokenField`; `combo_box` is `NSComboBox`. Windows builds both from a text field and a popup list.
- `undo_accelerators` goes: Undo and Redo are Edit menu items the app declares with `Ui.menu_bar` and wires to its `UndoStack`.
- `dirty_guard` and `unsaved_changes_dialog` become `unsaved_guard`: it sets the window's edited mark, hears the close request, and asks with a native alert whose buttons are Save, Don't Save and Cancel.
- `stepper`, the row of numbered step badges above a wizard, is not ported. A Mac assistant shows its steps in a sidebar or not at all; `wizard` is a page with Go Back and Continue.
- The 30 `Bool` props across the six submodules become tags.

## Host work

This issue adds no control. Each field is one that another issue adds:

- `field` shows its label with "Show a control's label beside it and make it the VoiceOver title", draws its message under the control in the secondary label colour or red, and announces a new message with "Announce status changes to VoiceOver". `help` is a help tag from "Add Ui.tooltip, Ui.link and a help button".
- `number_field` is a text field beside `Ui.stepper`. The date fields are `Ui.date_picker`, and they take roc-time's `GregorianDate`, as the picker does. `combo_box` and `suggest_field` are `Ui.combo_box` and `Ui.search_field`.
- `token_field` needs an `NSTokenField` builder. No issue in another area adds one yet, so it is named in this issue's dependencies as a need, and `token_field` can land after the rest.
- `masked_text_field` needs a text field that reports its selection with each edit and accepts one back. No issue adds that yet either. Today the host sets a field's string when it differs from the value (`host/Views.swift:438`), which puts the insertion point at the end, and no event carries a caret. A value must also never be written while the field holds marked text from an input method; the host already knows when it does (`host/Keys.swift:143`).

`focus_first_invalid` uses "Let an app move keyboard focus to a control"; the host already makes a referenced view first responder for the engine's focus command (`host/Host.swift:380-386`).

Everything runs on the main thread, in the turn of the event that caused it.

## Modelling

Quint: this issue adds no host state of its own. The interleaving it depends on, a value written back to a text field while the user is composing marked text or has moved the selection, belongs to the text field's model in the controls issue that adds selection reporting. This issue adds one witness to that model: an edit, the mask's reformatted value and caret, and a second keystroke, in that order, with the caret after the typed character.

roc-star: `tests/star/forms/correctness.roc` gains the glue's logic.

- A `Model` machine of the number field's draft: events `typed(text)`, `stepped(n)`, `blurred`, `valueSet(v)`. Rules: on blur the field shows `format_number` of the committed value or keeps the draft with an error, never a mix; a stepped value is inside the bounds; an external `valueSet` replaces a clean draft and never a dirty one.
- A `Model` machine of the unsaved guard: events `edited`, `saved`, `closeRequested`, `answered(Save | DontSave | Cancel)`. Rules: the window closes only when clean, or after `Save` succeeded, or after `DontSave`; `Cancel` leaves it open and dirty; at most one alert is open.
- Token rules under paste: the tokens after a paste are the old tokens followed by the new ones, without duplicates, up to the limit.

`perf.roc`: a keystroke in `suggest_field` over n options costs what `filter_options` costs, at most `NLogN`; a keystroke in a masked field is `Linear` in the field's length.

## Tests

`tests/apps/builders` gains a form with one of each field, driven by specs:

- `(fill (text-field "Phone") "0412345678")` shows `0412 345 678`; typing in the middle keeps the caret after the typed digit.
- Submitting with two empty required fields shows both messages and focuses the first.
- `(fill (text-field "Amount") "1.234,50")` under `(locale "de-DE")` commits 1234.50; Up steps it to 1235.50.
- Choosing the "Last quarter" preset sets both dates.
- Typing "jsm" in the suggest field lists "Jane Smith" first.
- Closing the window after an edit shows the alert; Cancel keeps the window; Don't Save closes it.
- `(expect-accessible (text-field "Name") :label "Name" :help "Enter a name")` after a failed submit.

## Documentation

- `docs/data.adoc`, "Forms" (reference): each field with its props and defaults and the AppKit control it is, the unsaved guard and the wizard.
- `docs/controls.adoc`: a how-to, "Build a form", written against Contacts' editor: lay it out with `Ui.form_grid`, choose when feedback shows, and guard unsaved changes. A Mermaid state diagram shows the guard: clean, edited, asking, then saved or discarded.
- `docs/ui.adoc`, "Builders" (reference): a link to "Forms" beside the controls a field wraps.
- Release note: "`Forms` fields: `field`, `section`, `number_field`, `masked_text_field`, date fields, `suggest_field`, `combo_box`, `token_field`, `unsaved_guard` and `wizard`."

## Examples

- Contacts (`examples/contacts`) gets the editor "Polish contacts into an address book" plans, built from these fields: a validated name and email, a masked phone number, tags in a token field, Undo and Redo in the Edit menu, and a prompt before discarding changes. The reader learns that a field is a control wrapped with its label and its message, and how one `Check` decides every message.
- Harbourline (`examples/business-dashboard`) gets its "Propose an investment" form, which takes what the proposed `ledger` app's transaction form was for: an amount in the user's currency, a date and a category in a combo box. This issue writes the form into the shell that "Add Harbourline, the one example that reads data from plots, maps and tables" builds. If the shell has not landed when this issue does, this issue is covered by `tests/apps/builders` and that issue writes the code.

A form with one of each field, for the specs, goes to `tests/apps/builders`.

## Open questions

- Should `wizard` be ported at all? Recommendation: yes, as the smallest thing that works, a page with Go Back and Continue driven by `wizard_next_step`. Setup flows are common, and the step logic is already ported.
- Should the number field use `NumberFormatter` in the host? Recommendation: no. Roc's parser accepts expressions, gives typed errors and behaves the same in a spec on every machine.

## References

- Windows: `platform/Forms.roc`, `platform/Forms*.roc`, `docs/guide-forms-and-formatting.adoc` ("Label fields and show feedback", "Choose specialized inputs, wizards, and undo history"), `examples/device-configurator`.
- https://developer.apple.com/documentation/appkit/nsgridview
- https://developer.apple.com/documentation/appkit/nsstepper
- https://developer.apple.com/documentation/appkit/nsdatepicker
- https://developer.apple.com/documentation/appkit/nstokenfield
- https://developer.apple.com/documentation/appkit/nscombobox
