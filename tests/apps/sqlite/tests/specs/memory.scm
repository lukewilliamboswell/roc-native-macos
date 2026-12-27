; A job with a memory limit ends inside a transaction and a stream of rows, once
; as it passes the limit and once by a stop. Both close, and nothing is kept.
(test "memory"
  (setup (worker-pool 1))
  (expect-jobs :cancelled 1 :lost-memory 1)
  (steps
    (click (button "Fill 16 MiB"))
    (await-work)
    (expect-visible (text "Lost(OutOfMemory)"))
    (expect-handles :database 0 :rows 0)
    (click (button "Fill 1 MiB"))
    (expect-workers :running 1)
    (click (button "Cancel"))
    (await-work)
    (expect-handles :database 0 :rows 0)
    (click (button "Visit"))
    (await-work)
    (expect-visible (text "[Int(1), Text(\"A visit\")]"))
    (expect-handles :database 0)))
