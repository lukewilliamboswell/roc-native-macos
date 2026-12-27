; Both alert answers restore the control that opened the question.
(test "alert"
  (steps
    (choose "Shortcuts")
    (press "cmd+n" :heard true)
    (focus (button "Reset Count…"))
    (click (button "Reset Count…"))
    (expect-tree (alert "Reset the count?")
      (alert "Reset the count?" :style warning
        (button "Keep Counting" :role cancel)
        (button "Reset" :role destructive)))
    (expect-accessible (alert "Reset the count?") :role window :label "alert")
    (expect-accessible (within (alert "Reset the count?") (button "Keep Counting")) :role button :label "Keep Counting")
    (expect-accessible (within (alert "Reset the count?") (button "Reset")) :role button :label "Reset")
    (click (within (alert "Reset the count?") (button "Keep Counting")))
    (expect-absent (alert "Reset the count?"))
    (expect-focused (button "Reset Count…"))
    (expect-visible (text "1"))
    (click (button "Reset Count…"))
    (click (within (alert "Reset the count?") (button "Reset")))
    (expect-absent (alert "Reset the count?"))
    (expect-focused (button "Reset Count…"))
    (expect-visible (text "0"))))
