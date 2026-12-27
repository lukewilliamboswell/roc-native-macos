; A preparation starts no program.
(test "preparation"
  (setup (worker-pool 1))
  (steps
    (click (button "In a preparation"))
    (await-work)
    (expect-visible (text "Err(WrongContext)"))))
