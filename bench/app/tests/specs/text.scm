; A label of a fixed size and an editor hold one long text. The label is not
; measured, so no text is laid out for a size.
(test "text"
  (setup
    (local-storage "bench-scenario" "text")
    (sizes "bench-size" 2000 16000 128000))
  (limits
    (growth 2 :command-bytes 1.1 :payload-bytes 1.1 :allocated-bytes 1.1 :fix "plans/ui/text-edits.md"))
  (steps
    (expect-growth linear)
    (expect-work (text-layout = 0))
    (focus (text-area "Bench text"))
    (select-text (text-area "Bench text") 10 10)
    (expect-text-range (text-area "Bench text") 10 10)
    (type (text-area "Bench text") "x")
    (expect-growth constant)
    (expect-text-range (text-area "Bench text") 11 11)
    (mark-metrics)
    (click (button "Change all"))
    (expect-growth linear)
    (expect-work (text-layout = 0))
    (expect-metric-delta set_text 1)))
