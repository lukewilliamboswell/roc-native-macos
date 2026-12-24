; To drag many selected rows costs what they are, whatever else the table holds.
; The table keeps the order of its keys in parts of 384. These sizes are half a part, one and
; two, so the work for a whole part grows from each size to the next.
(test "drag-rows"
  (setup
    (local-storage "ordered-size" "16000")
    (sizes "ordered-picked" 192 384 768))
  (steps
    (click (button "Pick many"))
    (expect-selected (list-row 1) true)
    (mark-metrics)
    (drag-row (list-row 1) last)
    (expect-growth linear)
    (expect-selected (list-row 1) false)
    (expect-metric-delta-at-most turns 3)))
