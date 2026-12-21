; One open folder and its 19,999 children all have nodes at mount.
; Only the first screenful should acquire native row views.
(test "outline keeps the visible tree and realizes a screenful"
  (setup
    (local-storage "rows-n" "20000")
    (local-storage "rows-list" "outline"))
  (steps
    (expect-metric-delta rows_created 20000)
    (expect-work (row-materialize >= 1) (row-materialize <= 24) (view-create <= 60))
    (expect-expanded (outline-row "alpha alpha 0") true)
    (expect-visible (within (outline "Benchmark outline") (text "bravo alpha 1")))))
