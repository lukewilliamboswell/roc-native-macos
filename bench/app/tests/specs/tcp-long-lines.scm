; A job reads lines of 1 MiB. Their bytes are searched once.
; How many receives bring them depends on how fast the job is. Each byte is copied
; at most four times.
(test "tcp-long-lines"
  (setup
    (local-storage "bench-scenario" "tcp-long-lines")
    (worker-pool 1)
    (live-effects tcp)
    (sizes "bench-size" 1 4 16))
  (steps
    (click (button "Open"))
    (await-work)
    (expect-growth linear (tcp-receive <= 1048576 :times size) (tcp-line-copy-bytes <= 4194304 :times size))
    (expect-visible (text "All answered"))
    (expect-handles :connection 0)))
