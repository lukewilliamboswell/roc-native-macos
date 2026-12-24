import Preset

## Decisions shared by the native close handler, all that replaces the preset
## in the editor, and the editor's alert.
Leave := [].{

	## What takes the place of the preset in the editor: another preset by its
	## id, a new one, the Sync Test, or an imported file that needs work.
	Next : [Preset(Str), Blank, SyncTest, Import({ text : Str, problems : List(Preset.FieldError) })]

	## `Replacing` asks before an edited preset is replaced.
	State : [Open, Asking, Replacing(Next), Closed]
	Action : [CloseRequest, Replace(Next), SaveAndClose, Discard, Cancel]
	Decision : [Keep, Ask, AskFirst(Next), Load(Next), Exit, SaveThenExit, SaveThenLoad(Next), CancelQuit]

	initial : State
	initial = Open

	## Edited JSON keeps the last valid picture while the raw input is unsaved.
	unsaved : Preset.Doc, Try(Preset.Doc, [NewPreset]), Str, Bool -> Bool
	unsaved = |draft, baseline, name, valid_text|
		!valid_text or match baseline {
			Err(NewPreset) => Bool.True
			Ok(saved) => name != saved.name or Preset.changed(draft, saved)
		}

	## A window close, a guarded quit and what replaces the preset ask the same
	## question.
	decide : State, Bool, Action -> Decision
	decide = |state, edited, action|
		match (state, action) {
			(Open, CloseRequest) => if (edited) Ask else Exit
			(Open, Replace(next)) => if (edited) AskFirst(next) else Load(next)
			# A quit takes over the question that is on the screen.
			(Replacing(_), CloseRequest) => Ask
			(Replacing(next), SaveAndClose) => SaveThenLoad(next)
			(Replacing(next), Discard) => Load(next)
			(Replacing(_), Cancel) => CancelQuit
			(Asking, SaveAndClose) => SaveThenExit
			(Asking, Discard) => Exit
			(Asking, Cancel) => CancelQuit
			_ => Keep
		}
}
