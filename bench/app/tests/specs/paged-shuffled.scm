; The numbers of the rows are in no order, so a range takes rows from everywhere.
; The page then holds a bit for each row of the list, and no other work grows.
(test "paged-shuffled"
  (setup
    (local-storage "bench-scenario" "paged-shuffled")
    (sizes "bench-size" 10000 100000 1000000))
  (steps
    (select (list-row 1))
    (expect-growth constant)
    (select (list-row 8000) :shift)
    (await-work)
    (expect-growth linear)
    (expect-visible (text "8000 selected"))
    (mark-metrics)
    (select (list-row 8001) :command)
    (await-work)
    (expect-visible (text "8001 selected"))
    ; A click writes the bits near one row, at any size.
    (expect-allocated-bytes-at-most :dev 170000)
    (expect-work (input-ignored = 0))))
