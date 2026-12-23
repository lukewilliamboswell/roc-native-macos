; 28 jobs wait and 4 compute without end, and one turn stops them. Then as
; many wait four times each. The three stops specs differ only in size.
(test "stops-32"
  (setup (worker-pool 5) (live-effects time) (local-storage "waits-jobs" "32"))
  (expect-jobs :cancelled 32)
  (steps
    (click (button "Stop waiting and endless jobs"))
    (await-work)
    (expect-visible (text "All ran at once"))
    (expect-workers :running 0 :waiting 0 :queued 0 :answered 1 :stopped 32 :lost 0)
    (click (button "Nap"))
    (await-work)
    (expect-visible (text "Naps: 32"))
    (expect-workers :running 0 :waiting 0 :answered 33 :stopped 32 :lost 0)))
