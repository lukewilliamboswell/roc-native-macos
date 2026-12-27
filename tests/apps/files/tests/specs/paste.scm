; Files that another app copied come with Edit > Paste, together and in order.
; What is no file counts as refused, and nothing comes while there are none.
(test "paste"
  (steps
    (press "cmd+v")
    (expect-visible (text "No files yet"))
    (copy-files "tests/fixtures")
    (press "cmd+v")
    (expect-visible (text "No files yet (1 refused)"))
    (copy-files "tests/fixtures/hello.txt" "tests/fixtures" "tests/fixtures/none.txt")
    (press "cmd+v")
    (expect-visible (text "1 file (3 refused)"))
    (press "cmd+v")
    (expect-visible (text "2 files (5 refused)"))
    (expect-handles :file 2)
    (click (button "Clear"))
    (expect-handles :file 0)))
