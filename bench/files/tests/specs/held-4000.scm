; 4000 files (the held-*.scm specs differ only in the count). To hold one
; more file, release it or read another takes the same turns, views and patches.
; HandleTableTests counts what the handle table does.
(test "held-4000"
  (steps
    (files (file-button "Hold files…") "tests/fixtures/note.txt" :times 4000)
    (expect-visible (text "4000 held"))
    (mark-metrics)
    (files (file-button "Hold files…") "tests/fixtures/note.txt")
    (expect-work (view-create = 0) (attr-apply <= 2))
    (expect-visible (text "4001 held"))
    (expect-metric-delta turns 1)
    (expect-metric-delta-at-most patches_emitted 1)
    (expect-metric-delta-at-most derived_calls_into_roc 4)
    (mark-metrics)
    (click (button "Release one"))
    (expect-work (view-create = 0) (attr-apply <= 2))
    (expect-visible (text "4000 held"))
    (expect-metric-delta turns 1)
    (expect-metric-delta-at-most patches_emitted 1)
    (expect-metric-delta-at-most derived_calls_into_roc 4)
    (mark-metrics)
    (click (button "Read one"))
    (await-work)
    (expect-work (view-create = 0) (attr-apply <= 2))
    (expect-visible (text "16 bytes"))
    (expect-metric-delta turns 2)
    (expect-metric-delta-at-most patches_emitted 1)
    (expect-metric-delta-at-most derived_calls_into_roc 8)))
