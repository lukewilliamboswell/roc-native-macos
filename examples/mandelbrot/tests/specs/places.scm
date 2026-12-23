; Only the last place is drawn. Each choice replaces the bands of the one before.
(test "places"
  (setup (worker-pool 2) (hold-worker-replies))
  (expect-jobs :cancelled 100)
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
    (expect-workers :answered 40 :lost 0)
    (screenshot "readme")))
