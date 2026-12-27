; Type right after launch, before the tasks have been read. The new tasks go
; after the saved ones, in order.
(test "early"
  (setup (hold-answers) (database "todos" "tests/fixtures/four.db"))
  (steps
    (expect-focused (text-field "New to-do"))
    (fill (text-field) "Buy milk")
    (press "Enter")
    (expect-text (text-field) "")
    (fill (text-field) "Buy bread")
    (click (button "Add"))
    (expect-text (text-field) "")
    (await-work)
    (expect-visible (within (list-row 4) (checkbox "Clear this too")))
    (expect-visible (within (list-row 5) (checkbox "Buy milk")))
    (expect-visible (within (list-row 6) (checkbox "Buy bread")))
    (expect-visible (text "4 of 6 left"))
    (reload)
    (await-work)
    (expect-visible (within (list-row 5) (checkbox "Buy milk")))
    (expect-visible (within (list-row 6) (checkbox "Buy bread")))))
