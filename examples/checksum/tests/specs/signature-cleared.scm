; Clear stops a check, also when no download was ever added.
(test "signature-cleared"
  (setup (live-effects cmd) (hold-answers))
  (expect-jobs :cancelled 1)
  (steps
    (files (file-button "Check Signature…") "tests/fixtures/Guide.txt")
    (expect-visible (text "Checking signatures…"))
    (click (button "Clear"))
    (await-work)
    (expect-absent (text "Checking signatures…"))
    (expect-absent (text "✗ Guide.txt: not accepted by macOS: no usable signature"))
    (expect-handles :file 0 :process 0)
    (files (file-button "Check Signature…") "tests/fixtures/Map.txt")
    (await-work)
    (expect-visible (text "✗ Map.txt: not accepted by macOS: no usable signature"))))
