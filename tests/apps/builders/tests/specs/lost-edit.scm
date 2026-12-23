;; The app removes the row in which a person types. The text stays in a sheet
;; until the person discards it, and the app does not quit over it.
(test "the text of a removed row stays"
  (setup (local-storage "gallery-page" "lost-edit"))
  (steps
    (focus (editable-text "Birch"))
    (type (editable-text "Birch") "Birch bark")
    (tick-interval 1000)
    (expect-absent (editable-text "Birch"))
    (expect-focused (within (sheet "The row that you were editing is no longer in the list.") (text-area "Your text")))
    (type (within (sheet "The row that you were editing is no longer in the list.") (text-area "Your text")) " and\nroot")
    (tick-interval 1000)
    (expect-visible (text "2 seconds"))
    (expect-text (within (sheet "The row that you were editing is no longer in the list.") (text-area "Your text")) "Birch bark and\nroot")
    (quit)
    (expect-visible (sheet "The row that you were editing is no longer in the list."))
    (click (within (sheet "The row that you were editing is no longer in the list.") (button "Discard")))
    (expect-absent (sheet "The row that you were editing is no longer in the list."))
    (expect-visible (editable-text "Cedar"))))
