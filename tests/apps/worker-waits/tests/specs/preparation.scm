; A preparation may not wait.
(test "preparation"
  (setup (worker-pool 1))
  (steps
    (click (button "Nap in a preparation"))
    (await-work)
    (expect-visible (text "Wrong context"))
    (expect-workers :answered 1 :lost 0 :stopped 0)))
