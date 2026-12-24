; Delete right behind a click on a row that has not loaded deletes that contact, and
; not the one that was selected before.
(test "delete-unloaded"
  (steps
    (await-work)
    (select (list-row "Noah Abbott"))
    (await-work)
    (hold-answers)
    (at-once
      (select (list-row 150))
      (click (button "Delete")))
    (await-work)
    (expect-visible (text "199 of 199"))
    (expect-visible (text "No contact selected"))
    (scroll 0)
    (await-work)
    (expect-visible (list-row "Noah Abbott"))
    (expect-selected (list-row "Noah Abbott") false)
    (fill (search-field) "Étienne Pascal")
    (await-work)
    (expect-visible (text "0 of 199"))))
