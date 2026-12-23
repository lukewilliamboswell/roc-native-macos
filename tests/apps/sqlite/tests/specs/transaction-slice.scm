; A job that computes in a transaction keeps its thread past its slice, although an
; older job never ends. Once the transaction is over it gives way, and the next one writes.
(test "transaction-slice"
  (setup (worker-pool 1))
  (expect-jobs :cancelled 2)
  (steps
    (require-slices)
    (click (button "Compute in a transaction"))
    (await-work :computing 1)
    (advance-time 10 :computing 1)
    (await-work :computing 2)
    (advance-time 10 :computing 2)
    (await-work :computing 3)
    (expect-workers :running 3 :answered 0 :preempted 0)
    (advance-time 5000 :computing 3)
    (await-work :computing 2)
    (expect-visible (text "[Int(2), Text(\"A visit\")]\n[Int(1), Text(\"Computed\")]"))
    (expect-workers :running 2 :answered 1 :preempted 1)
    (click (button "Cancel"))
    (await-work)
    (expect-handles :database 0)))
