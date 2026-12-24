; Closing the window or a quit asks about notes that are not saved.
(test "unsaved-notes"
  (setup (database "todos" "tests/fixtures/tea.db"))
  (steps
    (await-work)
    (click (button "Details for Buy biscuits"))
    (fill (within (popover "Details") (text-area)) "The round ones")
    (close-window)
    (expect-visible (alert "Do you want to quit To-Do?"))
    (click (within (alert "Do you want to quit To-Do?") (button "Don’t Quit")))
    (expect-text (within (popover "Details") (text-area)) "The round ones")
    (click (within (popover "Details") (button "Save Notes")))
    (await-work)
    (close-window)
    (expect-exit)))
