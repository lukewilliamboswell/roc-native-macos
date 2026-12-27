; The keyboard scrolls the results, although no row can be selected. The page asks for the
; rows at the end only when they come into sight.
(test "scrolled"
  (steps
    (drop "tests/fixtures/Guide.txt" :times 200)
    (await-work)
    (drop "tests/fixtures/Map.txt")
    (await-work)
    (expect-visible (text "201 wait for a digest"))
    (expect-absent (text "Map.txt"))
    (focus (list "Results"))
    (press "End")
    (await-work)
    (expect-visible (text "Map.txt"))
    (press "Home")
    (await-work)
    (expect-absent (text "Map.txt"))))
