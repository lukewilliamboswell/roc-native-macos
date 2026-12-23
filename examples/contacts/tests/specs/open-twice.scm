; Two rows whose cards are open already are opened behind one job. Both cards keep
; what was typed.
(test "open-twice"
  (setup (worker-pool 1) (database "book" "tests/fixtures/two.db"))
  (steps
    (await-work)
    (activate (list-row "Ada Bell"))
    (await-work)
    (fill (within (window "Ada Bell") (text-field "Company")) "Analytical Engines")
    (activate (list-row "Zoe Young"))
    (await-work)
    (fill (within (window "Zoe Young") (text-field "Company")) "Youngs")
    (hold-answers)
    (fill (search-field "Search contacts") "e")
    (activate (list-row "Ada Bell"))
    (activate (list-row "Zoe Young"))
    (activate (list-row "Ada Bell"))
    (await-work)
    (expect-text (within (window "Ada Bell") (text-field "Company")) "Analytical Engines")
    (expect-text (within (window "Zoe Young") (text-field "Company")) "Youngs")))
