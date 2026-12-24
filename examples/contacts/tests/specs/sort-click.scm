; A click on a row that has not loaded counts when the order changes before the
; rows come. It means the row of the order that the person saw.
(test "sort-click"
  (steps
    (await-work)
    (hold-answers)
    (press-column "company")
    (select (within (list "Contacts") (list-row 150)))
    (await-work)
    (expect-visible (text "étienne.pascal@example.com"))
    (expect-work (input-ignored = 0))))
