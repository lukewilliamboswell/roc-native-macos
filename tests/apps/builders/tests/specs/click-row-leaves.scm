; The app takes away the row on which the mouse is held. The click means that row,
; so it selects no other, and the selection stays as it was.
(test "a click on a row that leaves"
  (setup (local-storage "gallery-page" "lost-edit"))
  (steps
    (select (list-row "Fir"))
    (expect-visible (text "1 selected"))
    (select (list-row "Birch") :while (tick-interval 1000))
    (expect-absent (editable-text "Birch"))
    (expect-visible (text "1 seconds"))
    (expect-visible (text "1 selected"))
    (expect-selected (list-row "Fir") true)
    (expect-work (input-ignored = 1))
    ; The app goes on.
    (select (list-row "Cedar") :while (tick-interval 1000))
    (expect-visible (text "2 seconds"))
    (expect-visible (text "1 selected"))
    (expect-selected (list-row "Cedar") true)))
