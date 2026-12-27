(test "an ordinary field keeps its caret through a rewrite"
  (setup (env "MACOS_GALLERY_PAGE" "editing"))
  (steps
    (fill (text-field "Uppercase") "a😀c")
    (expect-text (text-field "Uppercase") "A😀C")
    (select-text (text-field "Uppercase") 2 2)
    (type (text-field "Uppercase") "b")
    (expect-text (text-field "Uppercase") "A😀BC")
    (expect-text-range (text-field "Uppercase") 3 3)
    (fill (text-field "Uppercase") "éx")
    (select-text (text-field "Uppercase") 0 1)
    (expect-text-range (text-field "Uppercase") 0 2)
    (type (text-field "Uppercase") "a")
    (expect-text (text-field "Uppercase") "AX")))
