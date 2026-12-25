; Another theme can have a control of another kind, and the keyboard goes to it.
(test "successors"
  (steps
    (press "cmd+4" :heard true)
    (focus (date-picker "Launch"))
    (menu "View" "Theme" "Studio")
    (expect-focused (date-picker "Launch"))
    ; A switch in one theme is a checkbox in the other.
    (focus (checkbox "Samples enabled"))
    (menu "View" "Theme" "System")
    (expect-focused (switch "Samples enabled"))
    ; A new page is not the same control.
    (press "cmd+2" :heard true)
    (focus (button "Add Page"))
    (menu "View" "Theme" "Paper")
    (expect-focused (button "Add Page"))
    (press "cmd+4" :heard true)
    (expect-absent (button "Add Page"))))
