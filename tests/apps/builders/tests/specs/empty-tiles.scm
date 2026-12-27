(test "an empty table has no tile views or window requests"
  (setup (local-storage "gallery-page" "empty-tiles"))
  (steps
    (expect-accessible (tiles "Samples") :label "Samples")
    (expect-absent (tile 1))
    (expect-metric-delta rows_created 0)
    (mark-metrics)
    (window-size 640 320)
    (expect-metric-delta turns 0)
    (expect-dump (window :width 640 :height 280
                   (vstack :views 1
                     (tiles :tiles 0 :with-views 0 :per-line 5 :height 240))))))
