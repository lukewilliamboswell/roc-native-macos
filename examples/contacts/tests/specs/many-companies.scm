; The sidebar has the 100 companies with the most people. The search finds the others,
; and a person who joins the chosen company can be hidden by the search.
(test "many companies"
  (setup (database "book" "tests/fixtures/companies.db"))
  (steps
    (await-work)
    (expect-visible (within (status-bar) (text "316 of 316")))
    (expect-visible (within (list "Groups") (list-row "Company 100")))
    ; Zebra has four people, so it takes the place of the last one of three.
    (scroll (list "Groups") 100)
    (expect-visible (within (list "Groups") (list-row "Zebra")))
    (expect-absent (within (list "Groups") (list-row "Company 203")))
    (fill (toolbar-search) "company 203")
    (await-work)
    (expect-visible (within (status-bar) (text "3 of 316")))
    (clear (toolbar-search))
    (await-work)
    (select (within (list "Groups") (list-row "Zebra")))
    (await-work)
    (expect-visible (within (status-bar) (text "4 of 316")))
    ; Somebody new without a company is in the book and selected, but not in this group.
    (press "cmd+n" :heard true)
    (fill (text-field "Name") "Ren Example")
    (press "Enter")
    (await-work)
    (expect-visible (within (status-bar) (text "4 of 317")))
    (expect-visible (text "No contact selected"))
    (select (within (list "Groups") (list-row "All Contacts")))
    (await-work)
    (expect-visible (text "Ren Example" 2))))
