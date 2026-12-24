; Many files cost in proportion, and one more costs the same however many are listed.
(test "files-sizes"
  (setup (worker-pool 1) (sizes "files" 64 256 1024))
  (steps
    (drop "tests/fixtures/Guide.txt" :times size)
    (await-work)
    (expect-growth linear (main-wake <= 1 :times size))
    (hold-answers)
    (drop "tests/fixtures/Map.txt")
    (await-work)
    (expect-growth constant)))
