; A label and an editor hold one long text.
(test "text"
  (setup
    (local-storage "bench-scenario" "text")
    (sizes "bench-size" 2000 16000 128000))
  (limits
    (mount 1 :mount-or-window 52 :fix "plans/foundation/17-measure-a-long-label-in-proportion.md")
    (event 2 :whole-turn 290 :fix "plans/foundation/17-measure-a-long-label-in-proportion.md")
    (growth 2 :command-bytes 1.1 :payload-bytes 1.1 :allocated-bytes 1.1 :fix "plans/ui/text-edits.md"))
  (steps
    (expect-growth linear)
    (focus (text-area "Bench text"))
    (select-text (text-area "Bench text") 10 10)
    (expect-text-range (text-area "Bench text") 10 10)
    (type (text-area "Bench text") "x")
    (expect-growth constant)
    (expect-text-range (text-area "Bench text") 11 11)
    (mark-metrics)
    (click (button "Change all"))
    (expect-growth linear)
    (expect-metric-delta set_text 1)))
