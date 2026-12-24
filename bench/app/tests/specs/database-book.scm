; A list over rows that stay in the database. A scroll asks for one page of them
; at every size. An edit puts every row in order again, in the job, and the page
; draws the rows in sight.
(test "database-book"
  (setup
    (local-storage "bench-scenario" "database-book")
    (worker-pool 1)
    (sizes "bench-size" 1000 8000 64000))
  (steps
    (click (button "Fill"))
    (await-work)
    (scroll (list "Book") 600)
    (await-work)
    (expect-growth constant)
    (expect-visible (text "Person 0000601"))
    (click (button "Edit"))
    (await-work)
    (expect-growth linear)
    (expect-work (roc-turn <= 3) (row-materialize <= 45) (view-create <= 140))
    (expect-visible (text "Person 0000601"))
    (expect-handles :database 1)))
