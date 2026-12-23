; A job writes one long list. Each piece of 64 KiB is one send.
(test "tcp-write"
  (setup
    (local-storage "bench-scenario" "tcp-write")
    (worker-pool 1)
    (live-effects tcp)
    (sizes "bench-size" 65536 1048576 16777216))
  (steps
    (click (button "Open"))
    (await-work)
    (expect-growth linear)
    (expect-visible (text "All answered"))
    (expect-handles :connection 0)))
