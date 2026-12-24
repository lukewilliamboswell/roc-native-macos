; The row above goes while the mouse is held, so the pressed row moves up.
(test "a click on a row that moves"
  (setup (local-storage "gallery-page" "lost-edit"))
  (steps
    (select (list-row "Cedar") :while (tick-interval 1000))
    (expect-absent (editable-text "Birch"))
    (expect-visible (text "1 selected"))
    (expect-selected (list-row "Cedar") true)))
