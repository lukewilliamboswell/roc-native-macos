; Another theme keeps what a person typed, what is open and the place on the page.
(test "themes"
  (steps
    ; Text that is typed stays, also while an input method writes it.
    (press "cmd+4" :heard true)
    (type (text-field "Project name") "Harbour wall")
    (menu "View" "Theme" "Studio")
    (expect-text (text-field "Project name") "Harbour wall")
    (compose (text-field "Project name") "ka")
    (menu "View" "Theme" "System")
    (expect-text (text-field "Project name") "Harbour wallka")
    (press "cmd+6" :heard true)
    (toggle (disclosure "For the printer"))
    (menu "View" "Theme" "Studio")
    (expect-visible (checkbox "Let pictures run over the edge"))
    ; A setting is a checkbox in one theme and a switch in the other.
    (press "cmd+3" :heard true)
    (toggle (checkbox "Samples enabled"))
    (expect-tree (slider "Opacity") (slider :value 80.0 :tint adaptive:00756a:2fd6c3))
    ; A label and a value fade with their control.
    (expect-tree (text "Opacity") (text "Opacity" :color secondary-label :text-style subheadline))
    (expect-tree (text "80%") (text "80%" :color secondary-label :design monospaced :text-style subheadline))
    (focus (list "Categories"))
    (menu "View" "Theme" "System")
    ; The sidebar is new too, for its tint, and keeps the keyboard.
    (expect-focused (list "Categories"))
    (expect-checked (switch "Samples enabled") false)
    (expect-disabled (slider "Opacity") true)
    (expect-tree (slider "Opacity") (slider :value 80.0))
    (press "ArrowUp")
    (expect-selected (list-row "Buttons") true)))
