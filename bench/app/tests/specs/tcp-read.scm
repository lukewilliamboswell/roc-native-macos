; A job reads a stream whose pieces each wait for an answer, so that each is one
; receive.
(test "tcp-read"
  (setup
    (local-storage "bench-scenario" "tcp-read")
    (worker-pool 1)
    (live-effects tcp)
    (sizes "bench-size" 65536 1048576 16777216))
  (steps
    (click (button "Open"))
    (await-work)
    (expect-growth linear)
    (expect-visible (text "All answered"))
    (expect-handles :connection 0)))
