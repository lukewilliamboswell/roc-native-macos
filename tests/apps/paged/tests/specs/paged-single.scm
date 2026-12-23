; A list that selects one row keeps it in the same set. A click on a row that has
; not loaded counts, and a Shift-click selects one row too.
(test "one row is selected, loaded or not"
  (setup
    (worker-pool 1)
    (local-storage "records" "1000")
    (local-storage "single" "yes"))
  (steps
    (await-work)
    (select (list-row "Record 2"))
    (expect-visible (text "1 selected"))
    (select (list-row 701))
    (await-work)
    (expect-visible (text "1 selected"))
    (expect-selected (list-row "Record 700") true)
    (focus (list "Records"))
    (press "ArrowDown")
    (await-work)
    (expect-selected (list-row "Record 701") true)
    (press "shift+ArrowDown")
    (await-work)
    (expect-selected (list-row "Record 702") true)
    (expect-visible (text "1 selected"))
    (expect-work (input-ignored = 0))))
