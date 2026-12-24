; A click on a notification starts the app. Its task is gone, so nothing changes. The
; one that waits for it goes too.
(test "reminder-click"
  (setup
    (initial-time 1835352000000)
    (database "todos" "tests/fixtures/four.db")
    (notifications allowed)
    (posted-notification "task-99" "Old" "" (date 2028 3 1) (time 9 0))
    (posted-notification "task-2" "Keep last" "")
    (click-notification "task-98"))
  (steps
    (await-work)
    (expect-visible (text "The task of this notification is no longer in the list."))
    (expect-visible (text "2 of 4 left"))
    (expect-no-notification "task-99")
    (expect-notification "task-2" "Keep last" "")
    ; Its task is found in a filter that hides it.
    (choose "Done")
    (click-notification "task-2")
    (expect-text (segmented) "All")
    (expect-selected (list-row 3) true)
    (expect-absent (text "The task of this notification is no longer in the list."))
    (await-work)))
