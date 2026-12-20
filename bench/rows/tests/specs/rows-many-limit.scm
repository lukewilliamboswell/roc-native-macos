; Leave an anchor without a prior selection, so the count measures
; the range alone. Keep the ten thousand rows nearest the click.
(test "shift caps a fifty thousand row range"
  (setup
    (local-storage "rows-n" "200000")
    (local-storage "rows-list" "many"))
  (steps
    (select (list-row 1))
    (select (list-row 1) :command)
    (expect-visible (text "0 selected"))
    (mark-metrics)
    (select (list-row 50000) :shift)
    (expect-work (row-materialize <= 150))
    (expect-visible (text "10000 selected"))
    (expect-metric-delta-at-most rows_created 10150)))
