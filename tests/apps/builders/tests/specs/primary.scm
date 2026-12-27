(test "primary"
  (steps
    (choose "Shortcuts")
    (press "ctrl+n" :heard false)
    (expect-visible (text "0"))
    (press "cmd+n" :heard true)
    (expect-visible (text "1"))))
