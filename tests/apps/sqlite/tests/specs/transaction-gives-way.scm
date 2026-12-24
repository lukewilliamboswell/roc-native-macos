; A job that computes gives way to an older one as soon as its transaction is over.
(test "transaction-gives-way"
  (setup (worker-pool 1) (hold-answers))
  (expect-jobs :cancelled 2)
  (steps
    (require-slices)
    (click (button "Compute in a transaction"))
    (await-work :computing 1)
    (advance-time 10 :computing 1)
    ; The second job has its transaction, and waits.
    (await-work :computing 1)
    (expect-workers :running 2 :waiting 1)
    (advance-time 10 :computing 1)
    (await-work :computing 2)
    ; The slice and the hour of the transaction end at once, so no thread is lent yet.
    (advance-time 3600000 :computing 2)
    ; The two jobs have both threads. The third answers only once one of them gave way.
    (click (button "Visit beside them"))
    (await-work 3)
    (expect-workers :running 2 :preempted 1)
    (click (button "Cancel"))
    (await-work)
    (expect-workers :running 0 :stopped 2 :lost 0)))
