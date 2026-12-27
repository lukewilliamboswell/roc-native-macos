; A book of the version before can't be brought up to date on a full disk. The window
; says so, and opens it with everybody in it once there is room.
(test "old-book-full-disk"
  (setup (worker-pool 1) (database "book" "tests/fixtures/one.db") (database-pages "book" 6))
  (steps
    (await-work)
    (expect-absent (list-row "Ada A. Liskov"))
    (expect-visible (text "The disk is full."))
    (database-pages "book" 1000)
    (click (button "Try Again"))
    (await-work)
    (select (list-row "Ada A. Liskov"))
    (await-work)
    (expect-visible (text "Computing Group" 2))))
