; Clearing applies to the whole list, even when Active hides the done rows.
(test "clear-completed"
  (setup
    (local-storage "todos" "todos/1\n42:-Keep first\n42:+Clear this\n18446744073709551615:-Keep last\n0:+Clear this too"))
  (steps
    (choose "Active")
    (expect-visible (text "2 of 4 left"))
    (expect-disabled (button "Clear Completed") false)
    (click (button "Clear Completed"))
    (expect-visible (text "2 of 2 left"))
    (expect-disabled (button "Clear Completed") true)
    (choose "All")
    (expect-absent (checkbox "Clear this"))
    (expect-absent (checkbox "Clear this too"))
    (expect-visible (checkbox "Keep first"))
    (expect-visible (checkbox "Keep last"))
    (expect-accessible (button "Remove Keep first") :label "Remove Keep first" :help "Remove Keep first")
    (click (button "Remove Keep first"))
    (expect-absent (checkbox "Keep first"))
    (expect-checked (checkbox "Keep last") false)))
