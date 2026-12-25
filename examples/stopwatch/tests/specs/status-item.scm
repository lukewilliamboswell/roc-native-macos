; The stopwatch runs from the menu bar, also while the window shows the timer.
(test "status item"
  (setup (initial-time 1700000000000))
  (steps
    (expect-text (status-item "Stopwatch") "")
    (choose "Timer")
    (menu-button (status-item "Stopwatch") "Start")
    (advance-time 0)
    (advance-time 1250)
    (tick-interval 47)
    (expect-text (status-item "Stopwatch") "0:01")
    ; The clock goes on, and its text for the menu bar stays the same. Only the
    ; backdrop hears of it.
    (advance-time 100)
    (mark-metrics)
    (tick-interval 47)
    (expect-metric-delta patches_emitted 1)
    (menu-button (status-item "Stopwatch") "Lap")
    (menu-button (status-item "Stopwatch") "Stop")
    (expect-interval 47 0)
    (choose "Stopwatch")
    (expect-visible (text "1 recorded"))
    (expect-accessible (status-item "Stopwatch") :label "Stopwatch" :value "0:01")
    (menu-button (status-item "Stopwatch") "Reset")
    (expect-text (status-item "Stopwatch") "")
    (expect-absent (text "1 recorded"))))
