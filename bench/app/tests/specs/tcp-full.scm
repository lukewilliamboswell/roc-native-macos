; One job has connections whose servers send without end. It reads one byte of each,
; and macOS holds the servers back until it reads another. What a page that falls
; behind does to a job is the stream benches' part.
(test "tcp-full"
  (setup
    (local-storage "bench-scenario" "tcp-full")
    (worker-pool 1)
    (live-effects tcp)
    (sizes "bench-size" 1 16 250))
  (steps
    (click (button "Open"))
    (await-work)
    (expect-growth linear)
    (expect-visible (text "All answered"))
    (expect-handles :connection 0)))
