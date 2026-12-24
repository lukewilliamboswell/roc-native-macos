; A pan sends the rectangle to show and draws no mark on the main thread, however
; many the drawing has.
(test "surface-pan"
  (setup
    (local-storage "bench-scenario" "surface")
    (sizes "bench-size" 250 1000 4000))
  (steps
    (expect-growth linear)
    (expect-probe (surface "Bench drawing") 2 2 :b 100 :tolerance 30)
    (click (button "Toggle"))
    (expect-work (roc-turn = 1) (mark-draw = 0))
    (expect-growth constant)
    (expect-probe (surface "Bench drawing") 2 2 :a 0)
    (expect-probe (surface "Bench drawing") 22 2 :b 100 :tolerance 30)))
