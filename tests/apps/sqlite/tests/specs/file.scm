; A person's database opens read-only.
(test "file"
  (setup (worker-pool 1))
  (steps
    (files "tests/fixtures/requests.db")
    (await-work)
    (expect-dump (window :width 360 :height 408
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
                       (text "Columns: id, method, ms, body\n[[Int(1), Text(\"GET\"), Real(12.5), Null], [Int(2), Text(\"POST\"), Real(0.25), Blob([0, 255])]]\nTruncated\nRead-only")))))
    ; The page keeps the file, and the job's database is closed.
    (expect-handles :file 1 :database 0)))
