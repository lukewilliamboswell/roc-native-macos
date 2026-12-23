; 7 jobs wait and 1 computes without end, and one turn stops them. Then as
; many wait four times each. The three stops specs differ only in size.
(test "stops-8"
  (setup (worker-pool 2) (live-effects time) (local-storage "waits-jobs" "8"))
  (expect-jobs :cancelled 8)
  (steps
    (click (button "Stop waiting and endless jobs"))
    (await-work)
    (expect-visible (text "All ran at once"))
    (expect-workers :running 0 :waiting 0 :queued 0 :answered 1 :stopped 8 :lost 0)
    (click (button "Nap"))
    (await-work)
    (expect-visible (text "Naps: 8"))
    (expect-workers :running 0 :waiting 0 :answered 9 :stopped 8 :lost 0)))
