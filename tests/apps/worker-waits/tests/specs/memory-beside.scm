; The only worker holds a state of 5 MiB. A plain job on it has its whole limit of
; 8 MiB, and a task whose own limit is below the state doesn't take it away.
(test "memory-beside"
  (setup (worker-pool 1))
  (expect-jobs :lost-memory 1)
  (steps
    (click (button "Prepare 5 MiB"))
    (await-work)
    (expect-visible (text "Naps: 1"))
    (expect-handles :file 1)
    (click (button "Fill 7 MiB"))
    (await-work)
    (expect-visible (text "Naps: 1"))
    (expect-workers :lost 0 :peak-mib-at-most 8)
    (expect-handles :file 1)
    (click (button "Use the 5 with a limit of 4"))
    (await-work)
    (expect-visible (text "Out of memory"))
    (expect-handles :file 1)
    (click (button "Prepare 5 MiB"))
    (await-work)
    (expect-visible (text "Naps: 1"))
    (expect-workers :lost 1 :started 1 :peak-mib-at-most 8)))
