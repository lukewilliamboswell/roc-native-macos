(test "a refused digit edit restores the native field even without a command"
  (setup (env "MACOS_GALLERY_PAGE" "editing"))
  (steps
    (fill (text-field "Digits") "12")
    (select-text (text-field "Digits") 1 1)
    (type (text-field "Digits") "x")
    (expect-text (text-field "Digits") "12")
    (expect-text-range (text-field "Digits") 1 1)
    (type (text-field "Digits") "a3")
    (expect-text (text-field "Digits") "132")
    (expect-text-range (text-field "Digits") 2 2)
    (expect-focused (text-field "Digits"))))
