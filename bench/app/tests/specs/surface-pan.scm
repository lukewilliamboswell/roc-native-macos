; A drag sends the rectangle to show and draws no mark on the main thread, however many
; the drawing has. All of its movements but the first come in one turn. The label says
; which part is shown, so it changes with each of them.
(test "surface-pan"
  (setup
    (local-storage "bench-scenario" "surface")
    (sizes "bench-size" 250 1000 4000))
  (steps
    (expect-growth linear)
    (expect-probe (surface "Bench drawing from 0, 0") 2 2 :b 100 :tolerance 30)
    (drag (surface "Bench drawing from 0, 0") 100 100 120 130 60)
    (expect-work (roc-turn = 4) (mark-draw = 0))
    (expect-growth constant)
    (expect-probe (surface "Bench drawing from -20, -30") 2 2 :a 0)
    (expect-probe (surface "Bench drawing from -20, -30") 22 32 :b 100 :tolerance 30)))
