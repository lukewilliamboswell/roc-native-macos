; 10, 100 and 1,000 files to remember. Each costs one small file. To open one of them in the
; next launch costs the same however many there are.
(test "remember-many"
  (setup
    (local-storage "bench-scenario" "remember-many")
    (sizes "bench-size" 10 100 1000))
  (steps
    (files (file-button "Remember…") "tests/fixtures/note.txt")
    (await-work)
    (expect-growth linear)
    (expect-work (view-create = 0) (file-read = 0))
    (expect-visible (text "All remembered"))
    (reload)
    (mark-metrics)
    (click (button "Open one"))
    (await-work)
    (expect-growth constant)
    ; The record, and the file.
    (expect-work (view-create = 0) (file-open = 2) (file-read = 1))
    (expect-visible (text "Opened"))))
