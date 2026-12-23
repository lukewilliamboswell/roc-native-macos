; Many requests of one site wait, each with a file that nothing else holds. The
; answer to one of them closes its file, while the others still wait.
(test "kept-open"
  (steps
    (drop "tests/fixtures/hello.txt" :times 32)
    (click (button "Keep Open"))
    (click (button "Clear"))
    (expect-visible (text "No files yet"))
    (expect-handles :file 32)
    (advance-time 1000)
    (expect-handles :file 31)
    (advance-time 1000)
    (expect-handles :file 30)
    (advance-time 30000)
    (expect-handles :file 0)))
