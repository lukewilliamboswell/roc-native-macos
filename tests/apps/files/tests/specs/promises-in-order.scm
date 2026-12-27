; A drop waits behind the one before it on the same zone. Everything else goes on. When
; a zone goes, nobody gets what was on its way there.
(test "promises-in-order"
  (steps
    (drop (promise "tests/fixtures/point.png"))
    (drop "tests/fixtures/hello.txt")
    (expect-visible (text "No files yet"))
    (click (button "Second Zone"))
    (drop (drop-zone 2) "tests/fixtures/latin.txt")
    (expect-visible (text "1 file"))
    (deliver-promise "tests/fixtures/point.png")
    (expect-visible (text "3 files"))
    (drop (drop-zone 2) (promise "tests/fixtures/longer.txt"))
    (click (button "Second Zone"))
    (deliver-promise "tests/fixtures/longer.txt")
    (expect-visible (text "3 files"))
    (expect-handles :file 3)))
