; The headings stand on each page, and a row that is taller than a page goes on.
(test "documents of several pages"
  (steps
    (click (button "People"))
    (await-work)
    (print-to-pdf :paper a4)
    (await-work)
    (expect-printed "People")
    (expect-page 1 "People" "Name" "Number" "Person 1")
    (expect-page 2 "Name" "Number")
    (expect-page 3 "Name" "Number")
    (click (button "Tall"))
    (await-work)
    (print-to-pdf)
    (await-work)
    (expect-printed "Tall" :pages 2)
    (expect-page 1 "Note" "line 1")
    (expect-page 2 "line 60" "after")))
