; A file that is no database does not open.
(test "damaged"
  (setup (worker-pool 1))
  (steps
    (files "tests/fixtures/damaged.db")
    (await-work)
    (expect-dump (window :width 360 :height 360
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
                       (text "Failed(Open(Sql({ code: 26, message: \"file is not a database\" })))")))))))
