; A job that computes in a transaction keeps its thread past its slice, although an
; older job never ends. After the transaction it gives way like any other.
(test "transaction-slice"
  (setup (worker-pool 1))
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
    (expect-workers :running 2 :waiting 0 :preempted 0)
    (advance-time 5000 :computing 2)
    ; The transaction is over, and the job waits again.
    (await-work :computing 1)
    (expect-workers :running 2 :waiting 1 :preempted 0)
    (advance-time 10 :computing 1)
    (await-work :computing 2)
    (advance-time 10 :computing 2)
    (await-work :computing 2)
    (expect-workers :running 2 :answered 0 :preempted 1)
    (click (button "Visit"))
    (await-work)
    (expect-visible (text "[Int(2), Text(\"A visit\")]\n[Int(1), Text(\"Computed\")]"))
    (expect-handles :database 0)))
