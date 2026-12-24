; A question about a quit that stays in a hidden window is seen by nobody. So the app does
; not quit, and the question is there when the window shows.
(test "hide and quit without showing"
  (setup (local-storage "window-start" "hiding"))
  (steps
    (menu-button (status-item "Clock") "Ask Where It Is")
    (fill (text-field "Note") "Unsaved")
    (close-window)
    (quit)
    (expect-window hidden)
    (menu-button (status-item "Clock") "Show")
    (click (within (alert "Quit without saving?") (button "Stay")))
    (expect-window visible)))
