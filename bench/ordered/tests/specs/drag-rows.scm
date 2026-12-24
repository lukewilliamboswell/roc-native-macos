; To drag many selected rows costs what they are, whatever else the table holds.
(test "drag-rows"
  (setup
    (local-storage "ordered-size" "16000")
    (sizes "ordered-picked" 64 256 1024))
  (steps
    (click (button "Pick many"))
    (expect-selected (list-row 1) true)
    (mark-metrics)
    (drag-row (list-row 1) last)
    (expect-growth linear)
    (expect-selected (list-row 1) false)
    (expect-metric-delta-at-most turns 3)))
