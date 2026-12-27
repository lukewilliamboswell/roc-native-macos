(test "Find belongs to the window in front, also a narrow one"
  (setup (local-storage "menu-page" "search-windows"))
  (steps
    (activate-window (window "Find Notes"))
    (window-size 240 260)
    (activate-window (window "Read Notes"))
    ; Find is dimmed here, and the shortcut of this window has its key.
    (press "cmd+f" :heard true)
    (expect-visible (within (window "Read Notes") (text "Shortcut")))
    (activate-window (window "Find Notes"))
    (press "cmd+f" :heard true)
    (expect-focused (within (window "Find Notes") (toolbar-search)))
    (expect-absent (within (window "Read Notes") (toolbar-search)))
    (fill (within (window "Find Notes") (toolbar-search)) "Ada")
    (expect-visible (within (window "Find Notes") (text "Query: [Ada]")))))
