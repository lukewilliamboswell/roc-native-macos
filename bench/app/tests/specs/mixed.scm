; Text in scripts that need other fonts, run right to left or join characters.
(test "mixed"
  (setup
    (local-storage "bench-scenario" "mixed")
    (sizes "bench-size" 1000 4000 16000))
  (steps
    (expect-growth linear)
    (expect-work (text-layout = 0))
    (focus (text-area "Bench text"))
    (select-text (text-area "Bench text") 7 7)
    (expect-text-range (text-area "Bench text") 7 7)
    ; The app gets the whole text, and nothing comes back.
    (type (text-area "Bench text") "م")
    (expect-growth linear)
    (expect-work (command-bytes = 0))
    (expect-text-range (text-area "Bench text") 8 8)
    (mark-metrics)
    (click (button "Change all"))
    (expect-growth linear)
    (expect-work (text-layout = 0))
    (expect-metric-delta set_text 1)))
