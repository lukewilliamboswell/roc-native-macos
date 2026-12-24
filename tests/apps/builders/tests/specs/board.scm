; A drag moves the selected rows together, within a list and to another list of
; the same table, and the app hears of it twice.
(test "drag rows between two lists"
  (setup (local-storage "gallery-page" "board"))
  (steps
    (select (within (list "To do") (list-row "Ash")))
    (select (within (list "To do") (list-row "Cedar")) :command)
    (mark-metrics)
    (drag-row (within (list "To do") (list-row "Cedar")) (before (within (list "To do") (list-row "Birch"))))
    (expect-metric-delta turns 2)
    (expect-metric-delta create_element 0)
    (expect-visible (within (list "To do") (within (list-row 1) (text "Ash"))))
    (expect-visible (within (list "To do") (within (list-row 2) (text "Cedar"))))
    (expect-visible (within (list "To do") (within (list-row 3) (text "Birch"))))
    ; Where they are already, the app hears nothing.
    (mark-metrics)
    (drag-row (within (list "To do") (list-row "Ash")) (before (within (list "To do") (list-row "Birch"))))
    (expect-metric-delta rows_moved 0)
    (drag-row (within (list "To do") (list-row "Ash")) (before (within (list "Done") (list-row "Fir"))))
    (expect-visible (within (list "Done") (within (list-row 1) (text "Elm"))))
    (expect-visible (within (list "Done") (within (list-row 2) (text "Ash"))))
    (expect-visible (within (list "Done") (within (list-row 3) (text "Cedar"))))
    (expect-visible (within (list "Done") (within (list-row 4) (text "Fir"))))
    (expect-selected (within (list "Done") (list-row "Ash")) true)
    (expect-selected (within (list "Done") (list-row "Cedar")) true)
    ; A row that isn't selected goes alone, also into an empty list.
    (drag-row (within (list "To do") (list-row "Birch")) (last (list "Done")))
    (expect-absent (within (list "To do") (list-row 1)))
    (drag-row (within (list "Done") (list-row "Birch")) (last (list "To do")))
    (expect-visible (within (list "To do") (within (list-row 1) (text "Birch"))))))
