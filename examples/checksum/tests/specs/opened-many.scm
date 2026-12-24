; One request to open files takes one turn, however many files it has. The list asks for the
; rows that it shows in another.
(test "opened-many"
  (setup (worker-pool 1) (hold-answers) (sizes "files" 8 32 128))
  (steps
    (open-files "tests/fixtures/Guide.txt" :times size)
    (expect-growth linear)
    (expect-work (roc-turn <= 2))
    (await-work)
    (expect-growth linear)))
