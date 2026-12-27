; One more file costs the same however many are listed (files-4.scm and
; files-32.scm differ only in that number and have the same bounds). A turn
; that sends or updates every row again fails at 32.
(test "files-32"
  (setup (worker-pool 1))
  (steps
    (drop
      "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt"
      "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt"
      "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt"
      "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt"
      "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt"
      "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt"
      "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt"
      "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt")
    (await-work)
    ; The list is first shown, with views for the rows in sight.
    (expect-work (view-create <= 90))
    (expect-visible (text "32 wait for a digest"))
    (hold-answers)
    (drop "tests/fixtures/Map.txt")
    (await-work)
    (expect-work (command-bytes <= 820) (refresh <= 19) (view-create <= 12) (attr-apply <= 55))))
