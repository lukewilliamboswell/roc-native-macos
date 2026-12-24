; The selected row is far out of sight, and the list doesn't hold it. Return brings it
; into sight and starts its edit, and what is typed right after goes into that edit.
(test "Return edits a selected row that is out of sight"
  (setup (local-storage "gallery-page" "sorted-edit"))
  (steps
    (select (list-row "Fir"))
    (scroll 199)
    (await-work)
    (expect-absent (editable-text "Fir"))
    (expect-visible (text "1 selected"))
    (at-once
      (press "Enter")
      (press "Q"))
    (await-work)
    (press "Enter")
    (expect-absent (editable-text "Fir"))
    (expect-visible (editable-text "q"))
    (expect-visible (text "1 selected"))
    (expect-work (input-ignored = 0))))
