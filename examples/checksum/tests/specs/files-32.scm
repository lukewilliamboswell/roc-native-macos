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
    (expect-visible (text "0 of 32 match"))
    (drop "tests/fixtures/Map.txt")
    (expect-work (command-bytes <= 212) (refresh <= 11) (view-create <= 9) (attr-apply <= 43))
    (await-work)
    (expect-work (command-bytes <= 376) (refresh <= 14) (view-create <= 9) (attr-apply <= 44))))
