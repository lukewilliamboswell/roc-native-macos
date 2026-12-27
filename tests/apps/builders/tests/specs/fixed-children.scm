; Children of a fixed size stay in place as a text appears beside them and as
; the only child leaves a stack inside another.
(test "a stack of fixed children gains and loses children"
  (setup
    (local-storage "gallery-page" "fixed-children"))
  (steps
    (expect-absent (text "Beside the boxes"))
    (toggle (checkbox "Note"))
    (expect-visible (text "Beside the boxes"))
    (toggle (checkbox "Note"))
    (expect-absent (text "Beside the boxes"))
    (toggle (checkbox "Last box"))
    (toggle (checkbox "Last box"))
    (toggle (checkbox "Note"))
    (expect-visible (text "Beside the boxes"))))
