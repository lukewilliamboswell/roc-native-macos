; The program opens the file that a person picked.
(test "show"
  (setup (worker-pool 1) (live-effects cmd))
  (steps
    (files (file-button "Show") "tests/fixtures/note.txt")
    (await-work)
    (expect-visible (text "Exited(0)\nA note."))
    (expect-handles :process 0)))
