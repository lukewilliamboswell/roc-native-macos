; The theme that was kept is there when the app starts, with its own fields and sidebar.
(test "paper"
  (setup (local-storage "theme" "Paper"))
  (steps
    (press "cmd+4" :heard true)
    (expect-visible (text "Paper. Light or dark as the system"))
    (expect-visible (checkbox "Samples enabled"))
    (type (text-field "Project name") "Harbour wall")
    (expect-text (text-field "Project name") "Harbour wall")
    (screenshot "paper")))
