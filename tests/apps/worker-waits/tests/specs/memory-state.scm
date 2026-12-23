; A prepared state counts toward the limit of the jobs that use it. A job that
; passes its limit takes the state with it, and the next job prepares it again. The
; state's file is open while a worker holds the state.
(test "memory-state"
  (setup (worker-pool 1))
  (expect-jobs :lost-memory 2)
  (steps
    (click (button "Prepare more than the limit"))
    (await-work)
    (expect-visible (text "Out of memory"))
    (expect-workers :answered 0 :lost 1)
    (click (button "Prepare 5 MiB"))
    (await-work)
    (expect-visible (text "Naps: 1"))
    (click (button "Add 4 MiB to the 5"))
    (await-work)
    (expect-visible (text "Out of memory"))
    (expect-workers :answered 1 :lost 2 :peak-mib-at-most 10)
    (expect-handles :file 0)
    (click (button "Prepare 5 MiB"))
    (await-work)
    (expect-visible (text "Naps: 1"))
    (expect-workers :answered 2 :lost 2 :stopped 0)
    (expect-handles :file 1)))
