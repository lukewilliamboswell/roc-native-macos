; 112 jobs wait and 16 compute without end, and one turn stops them. Then as
; many wait four times each. The three stops specs differ only in size.
(test "stops-128"
  (setup (worker-pool 17) (live-effects time) (local-storage "waits-jobs" "128"))
  (expect-jobs :cancelled 128)
  (steps
    (click (button "Stop waiting and endless jobs"))
    (await-work)
    (expect-visible (text "All ran at once"))
    (expect-workers :running 0 :waiting 0 :queued 0 :answered 1 :stopped 128 :lost 0)
    (click (button "Nap"))
    (await-work)
    (expect-visible (text "Naps: 128"))
    (expect-workers :running 0 :waiting 0 :answered 129 :stopped 128 :lost 0)))
