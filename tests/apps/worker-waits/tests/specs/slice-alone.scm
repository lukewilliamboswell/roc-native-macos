; A job that nobody waits for keeps its thread, however long it computes.
(test "slice-alone"
  (setup (worker-pool 1))
  (expect-jobs :cancelled 1)
  (steps
    (require-slices)
    (click (button "Endless job"))
    (await-work :computing 1)
    (advance-time 10 :computing 1)
    (advance-time 60000 :computing 1)
    (await-work :computing 1)
    (expect-workers :running 1 :started 1 :preempted 0)
    (click (button "Cancel"))
    (await-work)
    (expect-workers :running 0 :stopped 1 :preempted 0)))
