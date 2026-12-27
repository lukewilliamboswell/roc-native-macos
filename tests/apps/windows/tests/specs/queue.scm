(test "only the front sheet accepts input"
  (steps
    (click (button "New Contact…"))
    (click (within (sheet "New Contact") (button "Queue Review")))
    (expect-absent (sheet "Review"))
    (click (button "Queue Review"))
    (press "cmd+k" :heard true)
    (expect-visible (text "Sheet shortcut"))
    (dismiss (sheet))
    (expect-visible (within (sheet "Review") (text "Review ready")))
    (expect-tree (sheet "Review") (sheet "Review" :width _ :height _ _))
    (dismiss (sheet))
    (press "cmd+k" :heard true)
    (expect-visible (text "Owner shortcut"))))
