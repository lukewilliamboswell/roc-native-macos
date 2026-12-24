; A link that started the app waits until the tasks have been read. One that comes later
; shows its task at once, also if the filter hides it. It follows the task to
; where the person dragged it. A link to no task says so.
(test "link"
  (setup (hold-answers) (database "todos" "tests/fixtures/four.db") (open-url "roc-todos://task/2"))
  (steps
    (expect-absent (text "The link leads to no task here."))
    (await-work)
    (expect-absent (text "The link leads to no task here."))
    (expect-selected (list-row 3) true)
    (choose "Done")
    (open-url "roc-todos://task/4")
    (expect-text (segmented) "All")
    (expect-selected (list-row 1) true)
    (drag-row (list-row "Keep first") last)
    (open-url "roc-todos://task/2")
    (expect-selected (list-row 2) true)
    (open-url "roc-todos://task/4")
    (expect-selected (list-row 4) true)
    (open-url "roc-todos://task/99")
    (expect-visible (text "The link leads to no task here."))
    (expect-announcement 1 "The link leads to no task here.")
    (expect-selected (list-row 4) true)
    (open-url "roc-todos://task/2")
    (expect-absent (text "The link leads to no task here."))
    (open-url "roc-todos://task/1/delete")
    (expect-visible (text "The link leads to no task here."))
    (expect-announcement 2 "The link leads to no task here.")
    (await-work)))
