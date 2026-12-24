; Two jobs of one task without an end, and a short one of another, in a pool for one
; job. The second of the same task waits in the queue for as long as the first
; runs, and the short one passes it.
(test "slice-same-task-waits"
  (setup (worker-pool 1))
  (expect-jobs :cancelled 2)
  (steps
    (require-slices)
    (click (button "Count behind two endless jobs of one task"))
    (await-work :computing 1)
    (expect-workers :running 1 :queued 2 :started 1 :answered 0)
    (advance-time 10 :computing 1)
    (await-work :computing 1)
    (expect-visible (text "Naps: 1"))
    (expect-workers :running 1 :queued 1 :started 2 :answered 1 :preempted 0)
    (advance-time 1000 :computing 1)
    (await-work :computing 1)
    (expect-workers :running 1 :queued 1 :answered 1 :preempted 0)
    (click (button "Cancel"))
    (await-work)
    (expect-workers :running 0 :queued 0 :answered 1 :stopped 1 :lost 0)))
