; A menu stays what it was opened for while the page changes behind it.
(test "open menus"
  (setup (local-storage "menu-page" "element-menus"))
  (steps
    (context-menu (within (list "Menu rows") (list-row "First")))
    (press "Escape")
    (context-menu (within (list "Menu rows") (list-row "Second")) "Choose")
    (expect-visible (text "Chose Second"))
    (context-menu (within (list "Menu rows") (list-row "First")) "Choose")
    (expect-visible (text "Chose First"))
    (click (button "Remove First Soon"))
    (context-menu (within (list "Menu rows") (list-row "Second")))
    (advance-time 1000)
    (expect-absent (list-row "First"))
    (menu-item "Choose")
    (expect-visible (text "Chose Second"))
    (menu-button (menu-button "Options"))
    (menu-item "More" "Apply")
    (expect-visible (text "Applied"))))
