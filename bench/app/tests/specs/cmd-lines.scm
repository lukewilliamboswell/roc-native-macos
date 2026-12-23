; A job reads lines of a program that writes them as fast as it can. A line has at
; most 8 bytes with its end. Each byte is copied at most four times.
(test "cmd-lines"
  (setup
    (local-storage "bench-scenario" "cmd-lines")
    (worker-pool 1)
    (live-effects cmd)
    (sizes "bench-size" 1024 8192 65536))
  (steps
    (click (button "Open"))
    (await-work)
    (expect-growth linear (line-copy-bytes <= 32 :times size))
    (expect-visible (text "All read"))
    (expect-handles :process 0)))
