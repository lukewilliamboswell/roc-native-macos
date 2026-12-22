; Command-click changes one row, whatever is selected outside the window. A
; plain click and a click below the rows let go of rows out of sight.
(test "a gesture reaches rows out of sight"
  (setup
    (local-storage "rows-n" "20000")
    (local-storage "rows-list" "many"))
  (steps
    (select (list-row 1))
    (expect-visible (text "1 selected"))
    (select (list-row 5000) :command)
    (expect-visible (text "2 selected"))
    (select (list-row 5000) :command)
    (expect-visible (text "1 selected"))
    (expect-selected (list-row 5000) false)
    (select (list-row 5002))
    (expect-visible (text "1 selected"))
    (select (list-row 5001) :command)
    (select (list-row 5001) :command)
    (expect-visible (text "1 selected"))
    (select (list-row 9000) :command)
    (expect-visible (text "2 selected"))
    (deselect)
    (expect-visible (text "0 selected"))))
