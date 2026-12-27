; The window keeps the size that a person gives it while the clock runs, and grows for laps
; that need more room.
(test "keep the size of the window"
  (setup (initial-time 1700000000000))
  (steps
    (window-size 560 360)
    (click (button "Start"))
    (advance-time 0)
    (advance-time 1000)
    (tick-interval 47)
    (expect-dump (window :width 560 :height 360 :title-bar transparent :title "stopwatch" _ _ _))
    (click (button "Lap"))
    (expect-dump (window :width 560 :height 360 :title-bar transparent :title "stopwatch" _ _ _))
    (click (button "Lap"))
    (click (button "Lap"))
    (click (button "Lap"))
    (click (button "Lap"))
    (expect-dump (window :width 560 :height 568 :title-bar transparent :title "stopwatch" _ _ _))))
