; A photo that was taken with the camera on its side is shown upright, and a file that is no
; picture is a value that the app hears of.
(test "file"
  (steps
    (choose "File")
    (files "tests/fixtures/photo.jpg")
    (expect-visible (text "Chosen"))
    (expect-accessible (image "The given picture") :role image :label "The given picture")
    (expect-tree (image "The given picture") (file-image :pixels 32x64 :width 144 :height 116 :label "The given picture"))
    (expect-tree (image 2) (file-image :pixels 32x64 :width 16 :height 32))
    ; A second handle of the file reads nothing again.
    (mark-metrics)
    (files "tests/fixtures/photo.jpg")
    (expect-work (picture-decode = 0))
    (files "tests/fixtures/words.png")
    (expect-visible (text "NotAPicture"))
    (expect-tree (image "The given picture") (file-image :missing #t :width 144 :height 116 :label "The given picture"))
    (files "tests/fixtures/photo.jpg")
    (expect-visible (text "Chosen"))
    (expect-tree (image "The given picture") (file-image :pixels 32x64 :width 144 :height 116 :label "The given picture"))))
