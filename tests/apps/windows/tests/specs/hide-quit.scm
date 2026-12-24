; A hidden window with unsaved text shows itself to ask about a quit.
(test "hide and quit"
  (setup (local-storage "window-start" "hiding"))
  (steps
    (fill (text-field "Note") "Unsaved")
    (close-window)
    (expect-window hidden)
    (quit)
    (expect-window visible)
    (click (within (alert "Quit without saving?") (button "Stay")))
    (close-window)
    (quit)
    (click (within (alert "Quit without saving?") (button "Quit")))
    (expect-exit)))
