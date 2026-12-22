; New search results start at the top, even from the end of the list. A new
; order keeps the place, so the first rows stay out of sight.
(test "search-top"
  (steps
    (scroll 199)
    (expect-visible (list-row 200))
    (fill (search-field "Search contacts") "a")
    (expect-visible (list-row 1))
    ; Keys still reach the search field.
    (press "n")
    (expect-accessible (search-field "Search contacts") :value "an")
    (expect-visible (list-row 1))
    (scroll 25)
    (clear (search-field "Search contacts"))
    (expect-visible (list-row 1))
    (scroll 199)
    (press-column "company")
    (expect-visible (list-row 200))))
