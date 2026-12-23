; The page never holds these rows. Mounting, scrolling and choosing a range
; cost one page of rows, however many there are, and a job reads the rows of the
; range. Each step stays clear of the
; last row, where a page has fewer rows to make.
(test "paged"
  (setup
    (local-storage "bench-scenario" "paged")
    (sizes "bench-size" 10000 100000 1000000))
  (steps
    (expect-growth constant)
    (expect-metric-delta-at-most rows_created 150)
    (expect-metric-delta-at-most patches_emitted 400)
    (expect-visible (list-row "Item 0"))
    (select (list-row 1))
    (expect-growth constant)
    (expect-visible (text "1 selected"))
    (mark-metrics)
    (scroll (list 1) 7999)
    (expect-growth constant)
    (expect-visible (text "Item 7999"))
    (expect-metric-delta-at-most turns 3)
    (expect-metric-delta-at-most rows_created 150)
    (expect-metric-delta-at-most rows_removed 150)
    ; The first row has left the page and still anchors the range.
    (mark-metrics)
    (select (list-row 8000) :shift)
    (await-work)
    (expect-growth constant)
    (expect-visible (text "8000 selected"))
    (expect-metric-delta-at-most turns 2)
    (expect-metric-delta-at-most rows_created 0)
    (expect-metric-delta-at-most patches_emitted 100)
    (expect-allocations-at-most :dev 505)
    (scroll (list 1) 4000)
    (expect-growth constant)
    (expect-selected (list-row 4001) true)
    (select (list-row 4001) :command)
    (expect-growth constant)
    (expect-visible (text "7999 selected"))
    (expect-selected (list-row 4001) false)
    (expect-selected (list-row 4002) true)))
