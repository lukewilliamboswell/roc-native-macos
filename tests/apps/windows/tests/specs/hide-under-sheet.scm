; A window under a sheet hides once the sheet has its answer. A sheet that is asked for
; while the window is hidden opens with it.
(test "hide under a sheet"
  (setup (local-storage "window-start" "hiding"))
  (steps
    (menu-button (status-item "Clock") "Details")
    (click (button "Hide Window"))
    (expect-window visible)
    (click (button "Done"))
    (expect-window hidden)
    (menu-button (status-item "Clock") "Details")
    (expect-window hidden)
    (menu-button (status-item "Clock") "Show")
    (expect-window visible)
    (click (within (sheet "Details") (button "Done")))
    (expect-absent (sheet "Details"))))
