; The page keeps a person's database. The job read half of a stream
; of a file without a write-ahead log, and the page can use the database after it.
(test "kept-file"
  (setup (worker-pool 1))
  (steps
    (drop "tests/fixtures/requests.db")
    (await-work)
    (expect-visible (text "Kept after [Int(1)]"))
    (expect-handles :database 1 :rows 0)
    (click (button "Ask it"))
    (await-work)
    (expect-visible (text "Asked [[Int(1)]]"))
    (click (button "Let it go"))
    (await-work)
    (expect-handles :database 0)))
