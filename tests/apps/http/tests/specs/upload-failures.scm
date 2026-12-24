; A server that is not granted gets no file, and a file that has changed is not sent.
(test "upload-failures"
  (steps
    (fill (text-field) "https://example.org/")
    (files (file-button "Send File…") "tests/fixtures/lines.txt")
    (expect-denied 1)
    (expect-visible (text "NOT GRANTED"))
    (fill (text-field) "https://example.com/")
    (files (file-button "Send File…") "tests/fixtures/lines.txt")
    (fail-http "gone" :kind file-unreadable)
    (run-effect 2)
    (expect-visible (text "NO FILE"))
    (files (file-button "Send File…") "tests/fixtures/lines.txt")
    (expect-pending-effects 1)
    (click (button "Cancel"))
    (expect-pending-effects 0)
    (expect-handles :file 0)))
