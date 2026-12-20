(test "remaining tasks appear on the Dock icon"
  (steps
    (expect-dump (window :width _ :height _ :title _ :subtitle _ _ (dock-tile)))
    (fill (text-field) "Buy milk")
    (submit (text-field))
    (expect-dump (window :width _ :height _ :title _ :subtitle _ _ (dock-tile :badge "1")))
    (fill (text-field) "Walk the dog")
    (submit (text-field))
    (expect-dump (window :width _ :height _ :title _ :subtitle _ _ (dock-tile :badge "2")))
    (toggle (checkbox "Buy milk"))
    (expect-dump (window :width _ :height _ :title _ :subtitle _ _ (dock-tile :badge "1")))
    (toggle (checkbox "Walk the dog"))
    (expect-dump (window :width _ :height _ :title _ :subtitle _ _ (dock-tile)))))
