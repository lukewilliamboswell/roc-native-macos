; The digests of one drop reach the page in turns of at most 256, so that input
; comes between two of them. digests has fewer files.
(test "digests-4000"
  (setup
    (local-storage "bench-scenario" "files")
    (local-storage "bench-size" "4000")
    (hold-answers))
  (steps
    (mark-metrics)
    (files (file-button "Digest files…") "tests/fixtures/note.txt" :times 4000)
    (expect-allocated-bytes-at-most :dev 1892608)
    (expect-work (view-create = 0) (main-wake = 0))
    (mark-metrics)
    (await-work)
    (expect-work (view-create = 0) (attr-apply <= 2) (main-wake = 16))
    (expect-metric-delta turns 16)
    (expect-allocated-bytes-at-most :dev 1016904)
    (expect-visible (text "All digested"))))
