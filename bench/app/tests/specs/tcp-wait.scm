; The server answers only when every job has asked, so all of them wait at once
; beside the one worker, and a job that computes answers too.
(test "tcp-wait"
  (setup
    (local-storage "bench-scenario" "tcp-wait")
    (worker-pool 1)
    (live-effects tcp)
    (sizes "bench-size" 1 16 256))
  (steps
    (click (button "Open"))
    (await-work)
    (expect-growth linear)
    (expect-visible (text "All answered"))
    (expect-handles :connection 0)))
