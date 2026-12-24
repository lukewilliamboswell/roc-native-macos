; Zoom has marks at 0, 100, 200, 300 and 400 and stops only there. The other slider has
; the same marks and takes any value.
(test "a slider with marks"
  (setup (env "MACOS_GALLERY_PAGE" "slider-marks"))
  (steps
    (expect-text (slider "Zoom") "200")
    (slide (slider "Zoom") 260)
    (expect-visible (text "Zoom: 300"))
    (focus (slider "Zoom"))
    (press "ArrowRight")
    (expect-visible (text "Zoom: 400"))
    (press "ArrowRight")
    (press "ArrowDown")
    (expect-visible (text "Zoom: 300"))
    (decrement (slider "Zoom"))
    (expect-text (slider "Zoom") "200")
    (expect-accessible (slider "Zoom") :role slider :label "Zoom" :value "200")
    (slide (slider "Drag value") 260)
    (expect-visible (text "Drag value: 260"))
    (increment (slider "Drag value"))
    (expect-visible (text "Drag value: 280"))))
