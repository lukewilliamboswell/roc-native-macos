(test "Reload removes both documents and reopens the initial windows"
  (setup (local-storage "window-start" "multi"))
  (steps
    (click (within (window "Second") (button "Add")))
    (expect-visible (within (window "Second") (text "Count: 1")))
    (reload)
    (expect-work (view-remove >= 1))
    (expect-visible (within (window "First") (text "Count: 0")))
    (expect-visible (within (window "Second") (text "Count: 0")))))
