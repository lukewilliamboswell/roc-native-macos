(test "close-save"
  (setup (audio-clock manual))
  (steps
    (await-work)
    (click (button "New"))
    (fill (text-field "Preset name") "Aurora")
    (close-window)
    (click (within (alert "Save changes to “Aurora”?") (button "Save")))
    (expect-exit)))
