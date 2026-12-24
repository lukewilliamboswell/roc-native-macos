; The button opens its own panel, which covers the window until it is answered.
(test "panel"
  (steps
    (press "cmd+l" :heard true)
    (expect-focused (file-button "Choose Files…"))
    (press "Space")
    (cancel-files)
    (expect-focused (file-button "Choose Files…"))
    (expect-visible (text "No files yet"))
    (click (file-button "Choose Files…"))
    (files "tests/fixtures/hello.txt" "tests/fixtures")
    (expect-visible (text "1 file (1 refused)"))))
