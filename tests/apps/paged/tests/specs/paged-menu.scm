; A menu for a row that has not loaded opens when the row is there, and has its
; place among the clicks.
(test "a menu waits for its row"
  (setup
    (worker-pool 1)
    (local-storage "records" "1000"))
  (steps
    (await-work)
    (select (list-row "Record 2"))
    (select (list-row "Record 4") :shift)
    (context-menu (list-row "Record 3") "Select Only")
    (expect-visible (text "3 selected"))
    ; The click behind it waits for its row, and so does the menu behind the click.
    (hold-answers)
    (scroll 58)
    (select (list-row 66) :command)
    (context-menu (list-row 66))
    (expect-visible (text "3 selected"))
    (await-work)
    (expect-visible (text "4 selected"))
    (menu-item "Select Only")
    (expect-visible (text "4 selected"))
    (hold-answers)
    (scroll 800)
    (context-menu (list-row 801))
    (await-work)
    (expect-visible (text "4 selected"))
    (menu-item "Select Only")
    (expect-visible (text "1 selected"))
    (expect-selected (list-row "Record 800") true)
    ; The app has not decided a click after 5 seconds. A menu then asks again, and
    ; opens when the answer comes.
    (hold-answers)
    (select (list-row 601) :command)
    (advance-time 5000)
    (context-menu (list-row 602))
    (await-work)
    (expect-visible (text "2 selected"))
    (menu-item "Select Only")
    (expect-visible (text "1 selected"))
    (expect-selected (list-row "Record 601") true)
    (expect-work (input-ignored = 0))))
