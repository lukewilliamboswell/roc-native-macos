; The page never holds these 10,000 rows. Mounting, scrolling to the end and
; selecting every row cost one page of rows. The three rows-paged specs differ
; only in size and share their bounds, so a count that grows with the list fails.
(test "rows-paged-10000"
  (setup
    (local-storage "rows-n" "10000")
    (local-storage "rows-list" "paged"))
  (steps
    (expect-metric-delta-at-most rows_created 150)
    (expect-metric-delta-at-most patches_emitted 400)
    (expect-visible (list-row "alpha alpha 0"))
    (select (list-row 1))
    (expect-visible (text "1 selected"))
    (mark-metrics)
    (scroll 9999)
    (expect-visible (list-row 10000))
    (expect-metric-delta-at-most turns 3)
    (expect-metric-delta-at-most rows_created 150)
    (expect-metric-delta-at-most rows_removed 150)
    ; The first row has left the page and still anchors the range.
    (mark-metrics)
    (select (list-row 10000) :shift)
    (expect-visible (text "10000 selected"))
    (expect-metric-delta-at-most turns 2)
    (expect-metric-delta-at-most rows_created 0)
    (expect-metric-delta-at-most patches_emitted 100)
    (expect-allocations-at-most 350)
    (expect-allocated-bytes-at-most 90000)
    (scroll 5000)
    (expect-selected (list-row 5001) true)
    (select (list-row 5001) :command)
    (expect-visible (text "9999 selected"))
    (expect-selected (list-row 5001) false)
    (expect-selected (list-row 5002) true)))
