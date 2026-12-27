; The numbers of the rows are random in 64 bits, so no two lie near each other. The
; page then holds eight bytes for each selected row. The job puts them all into the
; set in one pass, so the sizes are small enough for that and too large for a pass
; for each row.
(test "paged-scattered"
  (setup
    (local-storage "bench-scenario" "paged-scattered")
    (sizes "bench-size" 4000 16000 64000))
  (steps
    (select (list-row 1))
    (expect-growth constant)
    (select-all)
    (await-work)
    (expect-growth linear)
    (expect-absent (text "1 selected"))
    (select (list-row 2) :command)
    (await-work)
    (expect-growth linear)
    (expect-selected (list-row 1) true)
    (expect-selected (list-row 2) false)
    (expect-work (input-ignored = 0))))
