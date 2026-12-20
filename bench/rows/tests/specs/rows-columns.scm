(test "three columns stay windowed at 200,000 rows"
  (setup
    (local-storage "rows-n" "200000")
    (local-storage "rows-list" "columns"))
  (steps
    (expect-metric-delta-at-most rows_created 150)
    (expect-visible (within (list-row 1) (text "alpha alpha 0")))
    (select (list-row 100001))
    (expect-visible (text "Selected echo yankee 100000, value 0"))))
