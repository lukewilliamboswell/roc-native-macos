; Two links can wait for the tasks. They are followed one after another, so the second
; leaves its note and the first its selection.
(test "links"
  (setup (hold-answers) (database "todos" "tests/fixtures/four.db")
    (open-url "roc-todos://task/2") (open-url "roc-todos://task/99"))
  (steps
    (await-work)
    (expect-visible (text "The link leads to no task here."))
    (expect-selected (list-row 3) true)))
