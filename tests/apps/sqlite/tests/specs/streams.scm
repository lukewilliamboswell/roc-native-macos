; A stream keeps its rows when the table changes, and ends with its database.
(test "streams"
  (setup (worker-pool 1))
  (steps
    (click (button "Streams"))
    (await-work)
    (expect-visible (text "600 rows beside a write\n600 rows of inner streams\n16 open: TooManyStreams({ limit: 16 })\nPieces of [256, 44]\nAfter the close: Err(Closed)"))
    (expect-handles :database 0 :rows 0)))
