; The page is whole while the tasks are being read, so nothing moves when they come.
(test "loading"
  (setup (hold-answers) (database "todos" "tests/fixtures/four.db"))
  (steps
    (expect-visible (segmented))
    (expect-disabled (checkbox "Mark all as done") true)
    (expect-absent (text "Nothing to do"))
    (expect-visible (button "Clear Completed"))
    (await-work)
    (expect-disabled (checkbox "Mark all as done") false)
    (expect-visible (text "2 of 4 left"))))
