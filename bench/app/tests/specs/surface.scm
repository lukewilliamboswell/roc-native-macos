; A drawing of many marks, of which a change moves one or all. A new scene is sent and drawn
; whole, so both cost in proportion to the marks shown. The last scene is of texts alone, and
; each `mark-draw` in it lays out one line.
(test "surface"
  (setup
    (local-storage "bench-scenario" "surface")
    (sizes "bench-size" 250 1000 4000))
  (steps
    (expect-growth linear)
    (expect-probe (surface "Bench drawing from 0, 0") 2 2 :b 100 :tolerance 30)
    (click (button "Change one"))
    (expect-growth linear)
    (expect-probe (surface "Bench drawing from 0, 0") 2 2 :r 100 :b 0 :tolerance 30)
    (click (button "Change all"))
    (expect-growth linear)
    (expect-probe (surface "Bench drawing from 0, 0") 2 2 :b 100 :tolerance 30)
    (expect-probe (surface "Bench drawing from 0, 0") 8 2 :r 100 :b 0 :tolerance 30)
    (click (button "Toggle"))
    (expect-growth linear)))
