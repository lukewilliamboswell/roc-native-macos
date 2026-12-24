; An app such as Mail promises a file and writes it only once it is dropped. The page
; hears of a drop in one turn, when all of its files are there.
(test "promises"
  (steps
    (drop "tests/fixtures/hello.txt" (promise "tests/fixtures/point.png") (promise "tests/fixtures/longer.txt"))
    (deliver-promise "tests/fixtures/longer.txt")
    (expect-visible (text "No files yet"))
    (mark-metrics)
    (deliver-promise "tests/fixtures/point.png")
    (expect-metric-delta turns 1)
    (expect-visible (text "3 files"))
    (expect-visible (text "point.png"))
    ; What the sender can't write counts as refused.
    (drop (promise "tests/fixtures/latin.txt") (promise "tests/fixtures/empty.txt"))
    (fail-promise "tests/fixtures/latin.txt")
    (expect-visible (text "3 files"))
    (deliver-promise "tests/fixtures/empty.txt")
    (expect-visible (text "4 files (1 refused)"))
    ; Stop gives the app what has come.
    (drop (promise "tests/fixtures/latin.txt") (promise "tests/fixtures/chunks.txt"))
    (deliver-promise "tests/fixtures/latin.txt")
    (stop-drop)
    (expect-visible (text "5 files (2 refused)"))
    ; What comes after that goes nowhere.
    (deliver-promise "tests/fixtures/chunks.txt")
    (expect-visible (text "5 files (2 refused)"))
    (expect-handles :file 5)
    (click (button "Clear"))
    (expect-handles :file 0)))
