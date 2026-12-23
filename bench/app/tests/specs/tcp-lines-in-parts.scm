; A job reads lines of 16 bytes that come 100 bytes at a time.
; How many receives bring them depends on how fast the job is. Each byte is copied
; at most four times.
(test "tcp-lines-in-parts"
  (setup
    (local-storage "bench-scenario" "tcp-lines-in-parts")
    (worker-pool 1)
    (live-effects tcp)
    (sizes "bench-size" 1024 8192 65536))
  (steps
    (click (button "Open"))
    (await-work)
    (expect-growth linear (tcp-receive <= 1 :times size) (tcp-line-copy-bytes <= 64 :times size))
    (expect-visible (text "All answered"))
    (expect-handles :connection 0)))
