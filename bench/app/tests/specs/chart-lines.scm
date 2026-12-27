; A line of many samples. A job makes and reduces them, so its work grows with them. What it
; sends, and what the page draws of it, depends on the width of the chart alone.
(test "chart-lines"
  (setup
    (local-storage "bench-scenario" "chart-lines")
    (worker-pool 1)
    (hold-answers)
    (sizes "bench-size" 1000 10000 100000))
  (steps
    (click (button "Draw"))
    (expect-growth constant)
    (await-work)
    (expect-growth linear)
    (expect-visible (text "Drawn"))
    (click (button "Turn over"))
    (expect-growth constant)
    (expect-work (mark-draw >= 8) (mark-draw <= 40))))
