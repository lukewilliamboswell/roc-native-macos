; The app hears Undo and Redo as the edits they are.
(test "undo and redo reach the app"
  (steps
    (choose (segmented) "Text")
    (type (text-area "Notes") "one")
    (expect-visible (text "1 lines, 3 bytes"))
    (press "cmd+z" :heard true)
    (expect-text (text-area "Notes") "")
    (expect-visible (text "1 lines, 0 bytes"))
    (press "cmd+shift+z" :heard true)
    (expect-text (text-area "Notes") "one")
    (expect-visible (text "1 lines, 3 bytes"))
    (type (search-field "Find cities") "north")
    (expect-visible (text "Edits: 1 · Submissions: 0"))
    (press "cmd+z" :heard true)
    (expect-text (search-field "Find cities") "")
    (expect-visible (text "Edits: 2 · Submissions: 0"))))
