(test "header request ignored"
  (setup (local-storage "gallery-page" "list-sort-ignored"))
  (steps
    (expect-sort "full name" ascending)
    (press-column "note")
    (expect-sort "full name" ascending)
    (expect-visible (text "No request"))
    (press-column "full name")
    (expect-sort "full name" ascending)
    (expect-visible (text "No request"))
    (expect-visible (within (list-row 1) (text "Ada")))))
