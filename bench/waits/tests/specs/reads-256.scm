; 256 jobs read a file of 4 MiB at once on a pool of four, and each asks for the
; whole of it. The three reads specs differ only in size.
(test "reads-256"
  (setup (worker-pool 4) (local-storage "waits-jobs" "256"))
  (steps
    (click (button "Read a file in each job"))
    (await-work)
    (expect-visible (text "Reads: 256"))
    (expect-workers :running 0 :waiting 0 :queued 0 :answered 257 :stopped 0 :lost 0)))
