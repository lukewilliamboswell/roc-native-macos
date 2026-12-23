; A range across section headings selects the contacts alone.
(test "range-sections"
  (setup
    (database "book" "tests/fixtures/four.db"))
  (steps
    (await-work)
    (press-column "name")
    (await-work)
    (expect-tree (list-row "H") (row :section #t (text "H" :text-style headline)))
    (select (list-row "Ada Bell"))
    (await-work)
    (mark-metrics)
    (select (list-row "Zoe Young") :shift)
    (await-work)
    (expect-visible (text "4 contacts selected"))
    (expect-metric-delta-at-most turns 2)
    (expect-selected (list-row "H") false)
    (expect-selected (list-row "Ben Hart") true)))
