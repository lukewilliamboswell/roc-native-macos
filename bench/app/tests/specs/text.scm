; A label of a fixed size and an editor hold one long text. The label is not
; measured, so no text is laid out for a size.
(test "text"
  (setup
    (local-storage "bench-scenario" "text")
    (sizes "bench-size" 2000 16000 128000))
  (steps
    (expect-growth linear)
    (expect-work (text-layout = 0))
    (focus (text-area "Bench text"))
    (select-text (text-area "Bench text") 10 10)
    (expect-text-range (text-area "Bench text") 10 10)
    ; The app gets the whole text, and nothing comes back.
    (type (text-area "Bench text") "x")
    (expect-growth linear)
    (expect-work (command-bytes = 0))
    (expect-text-range (text-area "Bench text") 11 11)
    (mark-metrics)
    (click (button "Change all"))
    (expect-growth linear)
    (expect-work (text-layout = 0))
    (expect-metric-delta set_text 1)))
