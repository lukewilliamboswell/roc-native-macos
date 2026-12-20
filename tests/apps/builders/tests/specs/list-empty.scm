(test "select all reaches an empty list"
  (setup (local-storage "gallery-page" "list-empty"))
  (steps
    (expect-visible (text "No request"))
    (select-all)
    (expect-visible (text "Select all requested"))))
