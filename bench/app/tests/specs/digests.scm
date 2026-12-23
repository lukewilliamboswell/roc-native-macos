; The digests of one drop are one request. A spec holds them until each file has
; its own, and then the page takes them in as few turns as it can. digests-4000
; has more of them than one turn takes.
(test "digests"
  (setup
    (local-storage "bench-scenario" "files")
    (hold-answers)
    (sizes "bench-size" 16 64 256))
  (steps
    (files (file-button "Digest files…") "tests/fixtures/note.txt" :times size)
    (expect-growth linear)
    (expect-work (view-create = 0) (main-wake = 0) (file-read = 0))
    (mark-metrics)
    (await-work)
    (expect-growth linear)
    (expect-work (view-create = 0) (attr-apply <= 2) (main-wake = 1) (file-read <= 256) (file-read-bytes <= 4096))
    (expect-metric-delta turns 1)
    (expect-visible (text "All digested"))))
