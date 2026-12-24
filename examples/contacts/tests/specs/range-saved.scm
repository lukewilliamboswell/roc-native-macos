; A range starts at the contact that the app selected after a save, not at the one
; that the person clicked before.
(test "range-saved"
  (setup
    (worker-pool 1))
  (steps
    (await-work)
    (select (within (list "Contacts") (list-row 5)))
    (await-work)
    (click (toolbar-item "New Contact"))
    (await-work)
    (fill (text-field "Name") "Zed Zzyzx")
    (click (button "Save"))
    (await-work)
    (scroll (list "Contacts") 194)
    (await-work)
    (expect-selected (list-row "Zed Zzyzx") true)
    (select (within (list "Contacts") (list-row 195)) :shift)
    (await-work)
    (expect-visible (text "7 contacts selected"))
    (scroll (list "Contacts") 0)
    (await-work)
    (expect-selected (list-row "Noah Abbott") false)))
