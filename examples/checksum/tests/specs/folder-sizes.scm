; A folder can have any number of files. The jobs own them, so the page hears of 64 files
; together, and what it does then is the same however many there are. A new digest to
; compare with is judged by a job, and the page gets only the totals and the rows in sight.
(test "folder-sizes"
  (setup (worker-pool 1) (hold-answers) (sizes "files" 64 256 1024))
  (steps
    (click (button "Choose Folder…"))
    (folder "tests/fixtures/revised" :times size)
    (await-work)
    (expect-growth linear (main-wake <= 1 :times size))
    (expect-work (roc-turn <= 10) (main-wake <= 20))
    (fill (text-field "Expected SHA-256") "db63d1790f91ee7b4a53c5ddbe554d5338f089c478f8a0a4432c0d2e03d9e55c")
    (await-work)
    (expect-growth linear (main-wake <= 1 :times size))
    (expect-work (roc-turn <= 5) (main-wake <= 10) (command-bytes <= 4000) (view-create = 0) (request-bytes <= 1000))
    (click (checkbox "Only problems"))
    (await-work)
    (expect-growth constant (main-wake <= 10))))
