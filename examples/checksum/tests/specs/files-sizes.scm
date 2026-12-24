; Many files cost in proportion, and one more costs the same however many are listed.
;
; A job has 64 files, and the page reads the 16 rows near those in sight again when a
; job reports and when it ends. Reports that come together are one read, so the reads
; differ from run to run, by less than two times, and their growth says nothing. The
; limits are for the 16 jobs of 1,024 files with a read for each report and each end.
(test "files-sizes"
  (setup (worker-pool 1) (sizes "files" 64 256 1024))
  (steps
    (drop "tests/fixtures/Guide.txt" :times size)
    (await-work)
    (expect-work (file-open <= 1024) (database-row <= 600) (database-step <= 300000) (roc-turn <= 70) (command-bytes <= 160000) (view-create <= 160))
    (hold-answers)
    (drop "tests/fixtures/Map.txt")
    (await-work)
    (expect-growth constant)))
