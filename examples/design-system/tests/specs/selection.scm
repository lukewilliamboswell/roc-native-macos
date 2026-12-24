; Set each kind of choice, and see what follows it.
(test "selection"
  (steps
    (press "cmd+3" :heard true)
    ; The first checkbox stands for the other three.
    (expect-checked (checkbox "Helpers on the canvas") mixed)
    (click (checkbox "Helpers on the canvas"))
    (expect-checked (checkbox "Rulers") true)
    (click (checkbox "Helpers on the canvas"))
    (expect-checked (checkbox "Grid") false)
    (toggle (switch "Snap to the grid"))
    (expect-checked (switch "Snap to the grid") false)
    (choose (radio-group "Align") "Centre")
    (choose (segmented "View") "Outline")
    (choose (dropdown "Units") "Inches")
    (expect-text (dropdown "Units") "Inches")
    (screenshot "selection")
    (slide (slider "Opacity") 35)
    (expect-visible (text "35%"))
    ; Only the marks are values.
    (slide (slider "Zoom") 162)
    (expect-visible (text "150%"))
    (increment (stepper "Copies"))
    (expect-accessible (level "Ink for the copies") :label "Ink for the copies" :value 3)
    (scroll-to (level "Rating"))
    (slide (level "Rating") 2)
    (expect-accessible (level "Rating") :label "Rating" :value 2)
    (screenshot "levels")))
