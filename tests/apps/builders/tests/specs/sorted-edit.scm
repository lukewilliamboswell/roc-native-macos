; The edit moves "Ash" from the start to the end before the Shift-click reads its rows.
(test "a click that ends an edit in a sorted table names the clicked row"
  (setup (local-storage "gallery-page" "sorted-edit"))
  (steps
    (select (list-row "Birch"))
    (focus (editable-text "Ash"))
    (fill (editable-text "Ash") "Zelkova")
    (select (list-row "Elm") :shift)
    (expect-visible (editable-text "Zelkova"))
    (expect-visible (text "3 selected"))
    (expect-selected (list-row 1) true)
    (expect-selected (list-row 3) true)
    (expect-selected (list-row 4) false)))
