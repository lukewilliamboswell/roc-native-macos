; Only the last place is drawn. Each choice replaces the streams of the one before.
; Jobs read the real clock, so that the picture for the manual shows a real time.
(test "places"
  (setup (worker-pool 2) (hold-answers) (live-effects time))
  (expect-jobs :cancelled 35)
  (steps
    (choose (dropdown) "Elephant Valley")
    (expect-text (dropdown) "Elephant Valley")
    (choose (dropdown) "Triple Spiral")
    (expect-text (dropdown) "Triple Spiral")
    (choose (dropdown) "Mini-brot")
    (expect-text (dropdown) "Mini-brot")
    (choose (dropdown) "Antenna")
    (expect-text (dropdown) "Antenna")
    (choose (dropdown) "Seahorse Valley")
    (await-work)
    (expect-text (dropdown) "Seahorse Valley")
    (expect-text (segmented) "600")
    (expect-workers :answered 7 :lost 0)
    (screenshot "readme")))
