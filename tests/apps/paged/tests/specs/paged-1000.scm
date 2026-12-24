; The page asks its worker for 1000 prepared records one window at a time.
; paged-1000 and paged-100000 differ only in the records, so turns, rows or
; commands that grow with the collection fail.
(test "paged-1000"
  (setup
    (worker-pool 1)
    (local-storage "records" "1000"))
  (steps
    (await-work)
    (expect-visible (list-row "Record 0"))
    (expect-metric-delta-at-most rows_created 150)
    (expect-metric-delta-at-most patches_emitted 400)
    ; Row 100 is not on the first page, so the click waits for its row.
    (select (list-row 100))
    (await-work)
    (expect-visible (text "1 selected"))
    (mark-metrics)
    (scroll 999)
    (await-work)
    (expect-visible (list-row "Record 999"))
    (expect-metric-delta-at-most turns 6)
    (expect-metric-delta-at-most rows_created 150)
    (expect-metric-delta-at-most rows_removed 150)
    (expect-metric-delta-at-most patches_emitted 400)
    ; The clicked row has left the page and still anchors the range. The
    ; worker answers with a bit for each row, so a range costs the page next to nothing.
    (mark-metrics)
    ; Judge the gesture alone, before the answer.
    (hold-answers)
    (select (list-row 1000) :shift)
    ; A highlight moves nothing, so the window is not measured for it.
    (expect-work (layout-pass = 0) (fitting-size = 0))
    (await-work)
    (expect-visible (text "901 selected"))
    (expect-selected (list-row 1000) true)
    (expect-metric-delta-at-most turns 2)
    (expect-metric-delta-at-most rows_created 0)
    (expect-metric-delta-at-most patches_emitted 100)
    (expect-allocations-at-most :dev 478)
    (expect-allocated-bytes-at-most :dev 174939)
    ; New results start at the top, from the end of the list.
    (fill (search-field) "Record 9")
    (await-work)
    (expect-visible (list-row "Record 9"))
    (expect-selected (list-row "Record 9") false)
    (scroll 100)
    (await-work)
    (clear (search-field))
    (await-work)
    (expect-visible (list-row "Record 0"))))
