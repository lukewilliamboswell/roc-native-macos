; The server answers only when every job has asked, so all of them wait at once
; beside the one worker, and a job that computes answers too. How many wakes of the main
; thread they share depends on when the answers come. A connection can cause eleven:
; the start and the end of its three waits, to connect, write and read, the end of the
; first slice of each of its four runs, and its answer. Three more are for all of them
; together: the start of the jobs, and the first slice and the answer of the job that
; computes.
(test "tcp-wait"
  (setup
    (local-storage "bench-scenario" "tcp-wait")
    (worker-pool 1)
    (live-effects tcp)
    (sizes "bench-size" 1 16 256))
  (steps
    (click (button "Open"))
    (await-work)
    (expect-growth linear (main-wake <= 14 :times size))
    (expect-visible (text "All answered"))
    (expect-handles :connection 0)))
