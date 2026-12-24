; A list can name many files that the folder lacks, and many with one name. The page asks
; the database for the rows in sight, and a file that comes finds its own name in an index.
; So neither goes through the 600 lines, as the steps of the database show.
(test "long-list"
  (setup (worker-pool 1))
  (steps
    (click (button "Choose Folder…"))
    (folder "tests/fixtures/long-list")
    (await-work)
    (expect-visible (text "600 missing"))
    (focus (list "Results"))
    (press "End")
    (await-work)
    (expect-work (database-step <= 4000))
    (expect-visible (text "600/Guide.txt"))
    (drop "tests/fixtures/Guide.txt" :times 64)
    (await-work)
    (expect-work (database-step <= 40000))
    (expect-visible (text "64 match, 600 missing"))))
