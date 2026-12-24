; The numbers of the rows are random in 64 bits, so no two lie near each other. The
; page then holds eight bytes for each selected row, whatever the list has.
(test "paged-scattered"
  (setup
    (local-storage "bench-scenario" "paged-scattered")
    (sizes "bench-size" 10000 100000 1000000))
  (steps
    (select (list-row 1))
    (expect-growth constant)
    (select (list-row 8000) :shift)
    (await-work)
    (expect-growth constant)
    (expect-visible (text "8000 selected"))
    (mark-metrics)
    (select (list-row 8001) :command)
    (await-work)
    (expect-growth constant)
    (expect-visible (text "8001 selected"))
    (expect-work (input-ignored = 0))))
