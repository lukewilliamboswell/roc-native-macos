; A job that passes its task's memory limit is lost, and closes its files. The
; job beside it answers. A task with room for the same list answers too.
(test "memory"
  (setup (worker-pool 1))
  (expect-jobs :lost-memory 1)
  (steps
    (click (button "Pass the memory limit"))
    (advance-time 1)
    (await-work)
    (expect-visible (text "Out of memory"))
    (expect-visible (text "Naps: 1"))
    (expect-workers :running 0 :answered 1 :lost 1 :stopped 0 :peak-mib-at-most 17)
    (expect-handles :file 0)
    (click (button "Stay within the memory limit"))
    (await-work)
    (expect-visible (text "Naps: 1"))
    (expect-workers :answered 2 :lost 1 :peak-mib-at-most 17)))
