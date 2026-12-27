; The app selects another record, out of sight, and as many as before. The next
; range starts at the record that is selected now.
(test "a range starts where the app has moved the selection"
  (setup
    (worker-pool 1)
    (local-storage "records" "2000")
    (local-storage "next" "yes"))
  (steps
    (await-work)
    (select (list-row 5))
    (expect-visible (text "1 selected"))
    (scroll 1000)
    (await-work)
    (click (button "Select Next"))
    (select (list-row 1010) :shift)
    (await-work)
    (expect-visible (text "1005 selected"))
    (scroll 0)
    (await-work)
    (expect-selected (list-row 5) false)
    (expect-selected (list-row 6) true)))
