; New search results start at the top, even from the end of the list. A new
; order keeps the place, so the first rows stay out of sight.
(test "search-top"
  (steps
    (await-work)
    (scroll 199)
    (await-work)
    (expect-visible (list-row 200))
    (fill (search-field "Search contacts") "a")
    (await-work)
    (expect-visible (list-row 1))
    ; Keys still reach the search field.
    (press "n")
    (expect-accessible (search-field "Search contacts") :value "an")
    (expect-visible (list-row 1))
    (scroll 25)
    (await-work)
    (clear (search-field "Search contacts"))
    (await-work)
    (expect-visible (list-row 1))
    (scroll 199)
    (await-work)
    (press-column "company")
    (await-work)
    (expect-visible (list-row 200))))
