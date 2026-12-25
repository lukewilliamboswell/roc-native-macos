; Another theme keeps what a person typed, what is open and the place on the page.
(test "themes"
  (steps
    ; A command of a menu keeps the name that is being edited in a list.
    (select (list-row "Harbour"))
    (focus (list "Palette"))
    (press "Enter") (press "q") (press "u")
    (menu "View" "Theme" "Studio")
    (expect-visible (within (list "Palette") (editable-text "qu")))
    ; Text that is typed stays, also while an input method writes it.
    (press "cmd+4" :heard true)
    (type (text-field "Project name") "Harbour wall")
    (menu "View" "Theme" "System")
    (expect-text (text-field "Project name") "Harbour wall")
    (compose (text-field "Project name") "ka")
    (menu "View" "Theme" "Studio")
    (expect-text (text-field "Project name") "ka")
    (press "cmd+6" :heard true)
    (toggle (disclosure "For the printer"))
    (menu "View" "Theme" "System")
    (expect-visible (checkbox "Let pictures run over the edge"))
    ; A setting is a switch in one theme and a checkbox in the other.
    (press "cmd+3" :heard true)
    (toggle (switch "Samples enabled"))
    (expect-tree (slider "Opacity") (slider :value 80.0))
    (focus (list "Categories"))
    (menu "View" "Theme" "Studio")
    (expect-focused (list "Categories"))
    (expect-checked (checkbox "Samples enabled") false)
    (expect-disabled (slider "Opacity") true)
    (expect-tree (slider "Opacity") (slider :value 80.0 :tint adaptive:00756a:2fd6c3))))
