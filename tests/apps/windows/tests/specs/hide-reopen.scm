; A window that starts hidden is never on the screen, until a click on the Dock icon. With a
; window on the screen that click does nothing, and one in the Dock comes back by itself, or
; when the app shows it.
(test "hide and reopen"
  (setup (local-storage "window-start" "hiding") (local-storage "window-hidden" "yes"))
  (steps
    (expect-window hidden)
    (tick-interval 100)
    (reopen)
    (expect-window visible)
    (expect-visible (text "Tick 1"))
    (mark-metrics)
    (reopen)
    (expect-work (roc-turn = 0))
    (set-window-state minimized)
    (reopen)
    (expect-visible (text "normal minimized normal"))
    (set-window-state minimized)
    (menu-button (status-item "Clock") "Show")
    (expect-visible (text "normal minimized normal minimized normal"))
    (set-window-state minimized)
    (menu-button (status-item "Clock") "Hide")
    (expect-window hidden)
    (menu-button (status-item "Clock") "Show")
    (expect-window visible)
    (expect-visible (text "normal minimized normal minimized normal minimized normal"))))
