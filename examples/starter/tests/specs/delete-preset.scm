; Ask about the saved preset even when the name field holds an unsaved edit.
(test "delete-preset"
  (limits
    (event 11 :whole-turn 25 :fix "plans/foundation/16-open-and-close-a-panel.md"))
  (steps
    (click (button "New"))
    (fill (text-field "Preset name") "Aurora")
    (click (button "Save As"))
    (expect-visible (text "Saved Aurora."))
    (fill (text-field "Preset name") "Unfinished")
    (click (button "Delete…"))
    (expect-visible (alert "Delete “Aurora”?"))
    (click (within (alert "Delete “Aurora”?") (button "Cancel")))
    (expect-absent (alert "Delete “Aurora”?"))
    (expect-text (text-field "Preset name") "Unfinished")
    (click (button "Delete…"))
    (click (within (alert "Delete “Aurora”?") (button "Delete")))
    (expect-absent (alert "Delete “Aurora”?"))
    (expect-visible (text "Deleted the preset."))
    (expect-disabled (button "Delete…") true)))
