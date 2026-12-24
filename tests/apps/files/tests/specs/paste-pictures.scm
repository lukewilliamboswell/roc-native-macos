; A picture that another app copied comes as a file, one for each picture and in order. A TIFF
; becomes a PNG. With a text beside it, a picture goes to the app when no text has the focus.
(test "paste-pictures"
  (steps
    (copy-pictures "tests/fixtures/point.png")
    (press "cmd+v")
    (expect-visible (text "1 file"))
    (expect-visible (text "Pasted picture.png"))
    (click (button "Clear"))
    (copy-pictures "tests/fixtures/point.tiff")
    (press "cmd+v")
    (expect-visible (text "1 file"))
    (expect-visible (text "Pasted picture.png"))
    (copy-pictures "tests/fixtures/point.png" "tests/fixtures/point.tiff" :text "Point")
    (press "cmd+v")
    (expect-visible (text "3 files"))
    (expect-handles :file 3)
    (click (button "Clear"))
    (expect-handles :file 0)))
