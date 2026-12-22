---
title: Label a form's fields, show their messages and guard unsaved work
area: pure-roc
kind: feature
size: M
depends_on: ["Port the pure half of Forms: checks, masks, numbers, date ranges and undo", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Forms.roc, platform/FormsValidation.roc, platform/test.roc, tests/star/forms, tests/apps/builders, bench/app, examples/contacts, docs/ui.adoc, docs/data.adoc, docs/controls.adoc, docs/search-config.tsv]
---

An app can build a form the way a Mac user expects one: labels in a right-aligned column, a message under the field that is wrong, the first wrong field focused after a failed submit, and a question before unsaved work is closed. Today `Ui.form` is a vertical stack that submits on Return, and a text field has no message. The logic is in "Port the pure half of Forms: checks, masks, numbers, date ranges and undo", and this plan puts it on AppKit's controls.

The fields with a format of their own are separate plans, because each needs different things: numbers, masks, dates, suggestions, tokens and wizards. Any `Ui` control works in `Forms.field` from the start.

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

	UnsavedGuardProps(ctx) := {
		dirty : Signal(ctx, [Clean, Dirty]),
		prompt : Str ?? "Save changes before closing?",
		on_save : Handler(ctx),
		on_discard : Handler(ctx),
	}

	## A control with its label and its message. In a `Ui.form_grid` the
	## label sits in the leading column, right-aligned, as System Settings
	## lays a form out.
	field : FieldProps(ctx), Elem(ctx) -> Elem(ctx)
	section : SectionProps, List(Elem(ctx)) -> Elem(ctx)

	## Move keyboard focus to the first field the last submit found invalid.
	focus_first_invalid : Signal(ctx, FormMeta) -> Elem(ctx)

	## Mark the window as edited and ask before it closes with unsaved work.
	unsaved_guard : UnsavedGuardProps(ctx) -> Elem(ctx)
}
```

```roc
Ui.form_grid({}, [
	Forms.field({ label: "Name", requirement: Required, feedback: name_feedback }, Ui.text_field(name, { on_input: set_name })),
	Forms.field({ label: "Email", feedback: email_feedback }, Ui.text_field(email, { on_input: set_email })),
])
```

`field`, `section` and `Feedback` keep the shape they have in `roc-native-windows`. What differs:

- `form_grid` and `label_placement` go: forms use `Ui.form_grid`.
- `dirty_guard` and `unsaved_changes_dialog` become `unsaved_guard`. It marks the window edited, listens to its close request, and opens a `Ui.alert` with Save, Don't Save and Cancel.
- `undo_accelerators` goes: Undo and Redo are Edit menu items that the app declares with `Ui.menu_bar` and wires to its `UndoStack`.
- `Bool` props become closed tag unions.

## Host work

None. `field` shows the label beside the control, and the feedback below it in the secondary label colour or red. It announces a new message to VoiceOver and gives `help` as a tooltip and a help button. `focus_first_invalid` uses the host's focus command. All of these exist.

## Modelling

Quint: this issue adds no host state, so it adds no model.

roc-star: `tests/star/forms/correctness.roc` gains a `Model` machine of the guard (`edited`, `saved`, `closeRequested`, `answered(Save | DontSave | Cancel)`). The window closes only when `Clean`, after `Save` succeeds or after `DontSave`. `Cancel` keeps it open and `Dirty`. At most one alert is open.

## Tests

`tests/apps/builders` gains a form:

- Submitting with two empty required fields shows both messages and focuses the first.
- `(expect-accessible (text-field "Name") :label "Name" :help "Enter a name")` after a failed submit.
- Closing the window after an edit shows the alert. Cancel keeps the window, and Don't Save closes it.

## Documentation

- `docs/data.adoc`, "Forms" (reference): `field`, `section`, `focus_first_invalid` and `unsaved_guard`.
- `docs/controls.adoc`, `[#build-a-form]` "Build a form" (how-to), with `[specs=…]` and `include::` from Contacts' editor: `Ui.form_grid`, `ValidationMode`, undo in the menu, and the guard with a state diagram.
- `docs/ui.adoc`, "Builders": links to "Forms" beside the controls.
- `docs/search-config.tsv`: `term` rows.
- Release note: "`Forms.field`, `section`, `focus_first_invalid` and `unsaved_guard` build a form with labels, messages and a guard."

## Examples

Contacts' editor (`examples/contacts`) gets checked name and email fields, Undo and Redo in the Edit menu over an `UndoStack`, and `unsaved_guard`.

## Performance

- **What can grow:** fields in a form. A keystroke in one field must not touch another.
- **Record:** the form specs of `tests/apps/builders` and Contacts' editor, and a scenario in `bench/app` with a form of 5, 50 and 200 fields.
- **Expected cost:** a keystroke is one turn, and `attr-apply` only for the field and its message: the same at all three sizes, with `view-create` 0. A `layout-pass` happens only when a message appears or goes. A submit checks each field once.
- **Look for:** `visible_feedback` computed again for every field because all read one `FormMeta` or draft record. An announcement or a tooltip set again with the same text.
- **Queries:** `turns`, `syncs`, `allocations` and `input_latency`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `Forms.field`, `section`, `focus_first_invalid` and `unsaved_guard` are exposed with no `Bool` in their props.
- [ ] A keystroke costs the same in a form of 5 and of 200 fields.
- [ ] The guard's `Model`, the specs above and Contacts' specs pass.
- [ ] The documentation above is in place, and `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- `roc-native-windows`: `platform/Forms.roc`, `platform/FormsValidation.roc`, `platform/FormsHistory.roc`, `docs/guide-forms-and-formatting.adoc` ("Label fields and show feedback").
