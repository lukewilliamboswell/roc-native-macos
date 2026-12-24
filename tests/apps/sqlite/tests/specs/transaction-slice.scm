; A job that computes in a transaction keeps its thread past its slice, although an
; older job never ends. So its transaction ends too, and another job can write.
(test "transaction-slice"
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
    (advance-time 10 :computing 2)
    (await-work :computing 2)
    (expect-workers :running 2 :waiting 0 :preempted 0)
    ; The hour of the transaction is over. The job ends it, and computes without end.
    (advance-time 3600000 :computing 2)
    (click (button "Visit beside them"))
    ; The third request answers once it has written.
    (await-work 3)
    (expect-visible (text "[Int(2), Text(\"A visit\")]\n[Int(1), Text(\"Computed\")]"))
    (expect-workers :running 2)
    (click (button "Cancel"))
    (await-work)
    (expect-workers :running 0 :stopped 2 :lost 0)
    (expect-handles :database 0)))
