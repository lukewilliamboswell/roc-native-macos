(test "seed session storage in order"
  (setup
    (initial-time 100)
    (session-storage "draft" "Old draft")
    (session-storage "draft" "Latest draft"))
  (steps
    (expect-visible (text "Latest draft"))
    (expect-visible (text "Mounted at 100"))
    (click (button "Change draft"))
    (advance-time 9223372036854775707)
    (reload)
    (expect-visible (text "Updated draft"))
    (expect-visible (text "Mounted at 9223372036854775807"))))
