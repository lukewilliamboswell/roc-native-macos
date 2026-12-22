; Text in scripts that need other fonts, run right to left or join characters.
(test "mixed"
  (setup
    (local-storage "bench-scenario" "mixed")
    (sizes "bench-size" 250 1000 4000))
  (limits
    (growth 2 :command-bytes 1.1 :payload-bytes 1.1 :allocated-bytes 1.5 :fix "plans/ui/text-edits.md"))
  (steps
    (expect-growth linear)
    (expect-work (text-layout = 0))
    (focus (text-area "Bench text"))
    (select-text (text-area "Bench text") 7 7)
    (expect-text-range (text-area "Bench text") 7 7)
    (type (text-area "Bench text") "م")
    (expect-growth constant)
    (expect-text-range (text-area "Bench text") 8 8)
    (mark-metrics)
    (click (button "Change all"))
    (expect-growth linear)
    (expect-work (text-layout = 0))
    (expect-metric-delta set_text 1)))
