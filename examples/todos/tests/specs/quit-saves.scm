; Quit right after two changes. The app stays until both are saved.
(test "quit-saves"
  (setup (worker-pool 1))
  (steps
    (await-work)
    (fill (text-field) "Buy milk")
    (hold-answers)
    (submit (text-field))
    (toggle (checkbox "Buy milk"))
    (quit)
    (expect-visible (checkbox "Buy milk"))
    (await-work)
    (expect-exit)))
