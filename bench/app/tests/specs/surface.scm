; A drawing of many marks, of which a change moves one or all.
(test "surface"
  (setup
    (local-storage "bench-scenario" "surface")
    (sizes "bench-size" 250 1000 4000))
  (limits
    (growth 2 :command-bytes 1.1 :allocations 1.1 :allocated-bytes 1.1 :mark-draw 1.1 :fix "plans/pure-roc/22-send-only-the-marks-that-changed.md"))
  (steps
    (expect-growth linear)
    (expect-probe (surface "Bench drawing from 0, 0") 2 2 :b 100 :tolerance 30)
    (click (button "Change one"))
    (expect-growth constant)
    (expect-probe (surface "Bench drawing from 0, 0") 2 2 :r 100 :b 0 :tolerance 30)
    (click (button "Change all"))
    (expect-growth linear)
    (expect-probe (surface "Bench drawing from 0, 0") 2 2 :b 100 :tolerance 30)
    (expect-probe (surface "Bench drawing from 0, 0") 8 2 :r 100 :b 0 :tolerance 30)))
