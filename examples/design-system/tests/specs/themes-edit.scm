; Another theme makes the lists anew, and keeps the name that is being edited in one.
(test "a name edited in a list and another theme"
  (steps
    ; A command of a menu keeps the name that is being edited in a list.
    (select (list-row "Harbour"))
    (focus (list "Palette"))
    (press "Enter") (press "q") (press "u")
    (menu "View" "Theme" "Studio")
    (expect-visible (within (list "Palette") (editable-text "qu")))))
