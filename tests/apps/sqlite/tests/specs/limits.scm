; A job has at most four databases, and a closed one makes room.
(test "limits"
  (setup (worker-pool 1))
  (steps
    (click (button "Limits"))
    (await-work)
    (expect-dump (window :width 360 :height 376
                   (vstack :views 1
                     (vstack :views 10
                       (button "Visit")
                       (button "Cells")
                       (button "Refusals")
                       (button "Limits")
                       (button "In a preparation")
                       (button "Endless query")
                       (button "Cancel")
                       (file-button "Open a database")
                       (button "Write beside a writer")
                       (text "Err(TooManyDatabases({ limit: 4 }))\nOk({})\n3 still open")))))
    (expect-handles :database 0)))
