import Preset

## Decisions shared by the native close handler and the editor's alert.
Leave := [].{
	State : [Open, Asking, Closed]
	Action : [CloseRequest, SaveAndClose, Discard, Cancel]
	Decision : [Keep, Ask, Exit, SaveThenExit, CancelQuit]

	initial : State
	initial = Open

	## Edited JSON keeps the last valid picture while the raw input is unsaved.
	unsaved : Preset.Doc, Try(Preset.Doc, [NewPreset]), Str, Bool -> Bool
	unsaved = |draft, baseline, name, valid_text|
		!valid_text or match baseline {
			Err(NewPreset) => Bool.True
			Ok(saved) => name != saved.name or Preset.changed(draft, saved)
		}

	## A window close and a guarded quit ask the same question.
	decide : State, Bool, Action -> Decision
	decide = |state, edited, action|
		match (state, action) {
			(Open, CloseRequest) => if (edited) Ask else Exit
			(Asking, SaveAndClose) => SaveThenExit
			(Asking, Discard) => Exit
			(Asking, Cancel) => CancelQuit
			_ => Keep
		}
}
