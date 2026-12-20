(test "a timer delivers while a sheet is presented"
  (steps
    (click (button "New Contact…"))
    (expect-dump (window :width _ :height _ :title "Windows" :position _ _ _ (dock-tile :progress "indeterminate")))
    (advance-time 49)
    (expect-absent (text "Timer completed"))
    (advance-time 1)
    (expect-visible (text "Timer completed"))
    (expect-visible (sheet "New Contact"))
    (expect-dump (window :width _ :height _ :title "Windows" :position _ _ _ (dock-tile :progress "determinate 1 1")))
    (dismiss (sheet))
    (expect-dump (window :width _ :height _ :title "Windows" :position _ _ (dock-tile)))))
