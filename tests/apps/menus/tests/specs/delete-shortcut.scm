(test "a shortcut takes the place of the Edit command"
  (setup (local-storage "menu-page" "edit-commands"))
  (steps
    (focus (list "Trees"))
    (select (list-row 2))
    (press "Backspace" :heard true)
    (expect-visible (text "Trees: Ash, Cedar"))
    (press "cmd+z" :heard true)
    (expect-visible (text "Trees: Ash, Birch, Cedar"))
    (click (button "Use the Delete key"))
    (focus (list "Trees"))
    (press "Backspace" :heard true)
    (expect-visible (text "Shortcut"))
    (expect-visible (text "Trees: Ash, Birch, Cedar"))))
