## Music reserves the whole window for the picture and lyrics in a full-screen Space.
Presentation := [].{
	show_controls : [Normal, Minimized, Zoomed, FullScreen] -> Bool
	show_controls = |state| state != FullScreen
}

## A zoomed window still has the usual controls.
expect [Normal, Minimized, Zoomed].all(Presentation.show_controls)

## Exiting full screen brings the panels back.
expect [Normal, FullScreen, Normal].map(Presentation.show_controls) == [Bool.True, Bool.False, Bool.True]
