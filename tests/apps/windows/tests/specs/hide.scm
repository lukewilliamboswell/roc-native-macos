; Closing hides the window. Its clock ticks on, with a turn and no layout for each tick,
; and the window has the new text in its place when it comes back.
(test "hide"
  (setup (local-storage "window-start" "hiding"))
  (steps
    (expect-window visible)
    (tick-interval 100)
    (expect-visible (text "Tick 1"))
    (close-window)
    (expect-window hidden)
    (mark-metrics)
    (tick-interval 100)
    (expect-work (roc-turn = 1) (layout-pass = 0) (fitting-size = 0) (arrange = 0))
    (tick-interval 100)
    (mark-metrics)
    (menu-button (status-item "Clock") "Show")
    (expect-work (roc-turn = 1) (layout-pass = 1))
    (expect-window visible)
    (expect-visible (text "Ticks: 3"))
    (expect-visible (text "Tick 3"))))
