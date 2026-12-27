; Files that another app promises arrive one by one, and the page hears of them once. AppKit
; takes milliseconds to ask for each, and more for each when there are many, so the sizes are small.
(test "promised-files"
  (setup
    (local-storage "bench-scenario" "files")
    (sizes "bench-size" 16 64 256))
  (steps
    (drop (promise "tests/fixtures/note.txt") :times size)
    (mark-metrics)
    (deliver-promise "tests/fixtures/note.txt" :times size)
    (expect-growth linear)
    (expect-work (view-create = 0) (attr-apply <= 2))
    (expect-visible (text "All held"))
    (expect-metric-delta turns 1)))
