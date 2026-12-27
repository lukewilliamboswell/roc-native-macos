; Two jobs without an end, each of a task of its own, and a short one share a pool for one job. Each gets a
; slice of 10 ms. After its own the second gives way, and the short one answers
; while both still compute.
(test "slices"
  (setup (worker-pool 1))
  (expect-jobs :cancelled 2)
  (steps
    (require-slices)
    (click (button "Count behind two endless jobs"))
    (await-work :computing 1)
    (expect-workers :running 1 :queued 2 :started 1 :answered 0 :preempted 0)
    (advance-time 9 :computing 1)
    (await-work :computing 1)
    (expect-workers :running 1 :queued 2 :started 1)
    (advance-time 1 :computing 1)
    (await-work :computing 2)
    (expect-workers :running 2 :queued 1 :started 2 :answered 0 :preempted 0)
    (advance-time 10 :computing 2)
    (await-work :computing 2)
    (expect-visible (text "Naps: 1"))
    (expect-workers :running 2 :queued 0 :started 3 :answered 1 :preempted 1)
    (click (button "Cancel"))
    (await-work)
    (expect-workers :running 0 :answered 1 :stopped 2 :preempted 1 :lost 0)))
