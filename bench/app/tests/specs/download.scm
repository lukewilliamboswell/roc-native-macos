; A response of 16 KiB, 256 KiB and 4 MiB. The host writes its body to a file, so the page
; pays the same at every size. A job then reads the file, and the page sends it to a server.
(test "download"
  (setup
    (local-storage "bench-scenario" "download")
    (sizes "bench-size" 16 256 4096))
  (steps
    (click (button "Download"))
    (stub-http "body" :file "tests/fixtures/kilobyte.txt" :times size)
    (mark-metrics)
    (run-effect 1)
    (expect-growth constant)
    (expect-work (roc-turn = 1) (file-read-bytes = 0) (view-create = 0) (attr-apply <= 2))
    (expect-visible (text "Downloaded"))
    (expect-metric-delta turns 1)
    (click (button "Read"))
    (await-work)
    (expect-growth linear)
    (expect-visible (text "Every chunk arrived"))
    (stub-http "taken" :status 201)
    (mark-metrics)
    (click (button "Send"))
    (run-effect 2)
    (expect-growth constant)
    (expect-work (file-read-bytes = 0) (view-create = 0))
    (expect-visible (text "Sent"))
    (expect-metric-delta turns 2)))
