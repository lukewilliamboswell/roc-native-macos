; Cancel releases the held quit, so a second Quit can ask again.
(test "quit-save"
  (setup (audio-clock manual))
  (steps
    (await-work)
    (click (button "New"))
    (fill (text-field "Preset name") "Aurora")
    (quit)
    (click (within (alert "Save changes to “Aurora”?") (button "Cancel")))
    (expect-absent (alert "Save changes to “Aurora”?"))
    (expect-text (text-field "Preset name") "Aurora")
    (quit)
    (click (within (alert "Save changes to “Aurora”?") (button "Save")))
    (expect-exit)))
