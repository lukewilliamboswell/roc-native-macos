; A chart of many bars, of which a change moves one or all. The page makes a new drawing and new
; parts for VoiceOver and sends them whole, so both cost in proportion to the bars. The axis and the
; names keep their number.
(test "chart"
  (setup
    (local-storage "bench-scenario" "chart")
    (sizes "bench-size" 100 320 1000))
  (steps
    (expect-growth linear)
    (expect-work (mark-draw >= 100))
    (click (button "Change one"))
    (expect-growth linear)
    (expect-work (mark-draw >= 100))
    (click (button "Change all"))
    (expect-growth linear)
    (expect-work (mark-draw >= 100))
    ; The readout is a drawing of its own, for one bar.
    (hover (surface "Bench chart") 200 100)
    (expect-growth constant)
    (expect-work (mark-draw <= 8))
    (hover (surface "Bench chart") 300 100)
    (expect-growth constant)
    (expect-work (roc-turn = 1) (mark-draw <= 8))))
