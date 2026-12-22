(test "internal"
  (setup (worker-pool 1))
  (expect-jobs :failed 3)
  (steps
    (await-work)
    (fill (text-field) "internal:")
    (await-work)
    (expect-visible (text "Conditional: internal fault"))
    (fill (text-field) "one two")
    (await-work)
    (expect-visible (text "Conditional: 2"))))
