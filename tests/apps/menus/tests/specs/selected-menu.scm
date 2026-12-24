; A menu is for the selected rows if the clicked row is one of them, and for the
; clicked row otherwise. The selection stays.
(test "selected menus"
  (setup (local-storage "menu-page" "selected-menus"))
  (steps
    (select (within (list "Songs") (list-row "Song 3")))
    (select (within (list "Songs") (list-row "Song 5")) :command)
    (context-menu (within (list "Songs") (list-row "Song 4")) "Remove Song")
    (expect-visible (text "Removed 4"))
    (expect-selected (within (list "Songs") (list-row "Song 3")) true)
    (expect-selected (within (list "Songs") (list-row "Song 5")) true)
    ; A row that goes away behind the open menu isn't one of its rows.
    (click (button "Remove Song 2 Soon"))
    (context-menu (within (list "Songs") (list-row "Song 5")))
    (advance-time 1000)
    (expect-absent (within (list "Songs") (list-row "Song 2")))
    (menu-item "Remove 2 Songs")
    (expect-visible (text "Removed 3, 5"))
    ; A search hides a selected row, so the menu isn't for that one.
    (select (within (list "Songs") (list-row "Song 10")))
    (select (within (list "Songs") (list-row "Song 7")) :command)
    (fill (search-field "Find songs") "1")
    (context-menu (within (list "Songs") (list-row "Song 10")) "Remove Song")
    (expect-visible (text "Removed 10"))
    (select (within (list "One song") (list-row "Song 1")))
    (context-menu (within (list "One song") (list-row "Song 11")) "Remove Song")
    (expect-visible (text "Removed 11"))))
