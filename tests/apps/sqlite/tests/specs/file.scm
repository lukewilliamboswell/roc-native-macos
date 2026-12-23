; A person's database opens read-only.
(test "file"
  (setup (worker-pool 1))
  (steps
    (files "tests/fixtures/requests.db")
    (await-work)
    (expect-visible (text "Columns: id, method, ms, body\n[[Int(1), Text(\"GET\"), Real(12.5), Null], [Int(2), Text(\"POST\"), Real(0.25), Blob([0, 255])]]\nTruncated\nRead-only"))
    ; The host reads the header itself, once, to see if SQLite may read the file as it is.
    (expect-work (file-read = 1) (file-read-bytes = 20))
    ; The page keeps the file, and the job's database is closed.
    (expect-handles :file 1 :database 0)))
