; New search results start at the top, even from the end of the list. A new
; order keeps the place, so the first rows stay out of sight.
(test "search-top"
  (steps
    (await-work)
    (scroll (list "Contacts") 199)
    (await-work)
    (expect-visible (within (list "Contacts") (list-row 200)))
    (fill (toolbar-search) "a")
    (await-work)
    (expect-visible (within (list "Contacts") (list-row 1)))
    ; Keys still reach the search field.
    (press "n")
    (expect-accessible (toolbar-search) :value "an")
    (expect-visible (within (list "Contacts") (list-row 1)))
    (scroll (list "Contacts") 25)
    (await-work)
    (clear (toolbar-search))
    (await-work)
    (expect-visible (within (list "Contacts") (list-row 1)))
    (scroll (list "Contacts") 199)
    (await-work)
    (press-column "company")
    (await-work)
    (expect-visible (within (list "Contacts") (list-row 200)))))
