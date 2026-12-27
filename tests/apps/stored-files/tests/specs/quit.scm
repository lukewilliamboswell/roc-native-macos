; The task lets its job finish, so the app is still there after Quit. It ends by
; itself when the page has had the answer.
(test "quit"
  (steps
    (files "tests/fixtures/one.txt")
    (hold-answers)
    (click (button "Store in job"))
    (quit)
    (expect-visible (text "Nothing asked"))
    (await-work)
    (expect-exit)))
