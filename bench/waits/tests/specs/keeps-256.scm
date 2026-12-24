; 256 jobs of one task each make a list of 4 MiB and compute without end, on a pool of
; four. Four of them begin, and no slice that ends lets another one begin. The three
; keeps specs differ only in size.
(test "keeps-256"
  (setup (worker-pool 4) (local-storage "waits-jobs" "256"))
  (expect-jobs :cancelled 256)
  (steps
    (require-slices)
    (click (button "Keep a list in each job"))
    (await-work :computing 4)
    (advance-time 10 :computing 4)
    (await-work :computing 4)
    (advance-time 10 :computing 4)
    (await-work :computing 4)
    (advance-time 1000 :computing 4)
    (await-work :computing 4)
    (expect-workers :running 4 :queued 252 :started 4 :answered 0)
    (click (button "Stop them"))
    (await-work)
    (expect-workers :running 0 :queued 0 :stopped 4 :lost 0)))
