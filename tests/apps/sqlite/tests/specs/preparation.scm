; A preparation opens no database.
(test "preparation"
  (setup (worker-pool 1))
  (steps
    (click (button "In a preparation"))
    (await-work)
    (expect-dump (window :width 360 :height 344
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
                       (text "Err(WrongContext)")))))))
