; macOS says what it knows about each file. Only a signed file would get a check
; mark, and no Mac is sure to have one, so logic/Signature.roc tests that answer.
(test "signature"
  (setup (live-effects cmd) (hold-answers))
  (steps
    (files (file-button "Check Signature…") "tests/fixtures/Guide.txt" "tests/fixtures/Map.txt")
    (expect-visible (text "Checking signatures…"))
    (await-work)
    (expect-visible (text "✗ Guide.txt: not accepted by macOS: no usable signature\n✗ Map.txt: not accepted by macOS: no usable signature"))
    (expect-visible (text "macOS accepts the signature of 0 of 2"))
    (expect-visible (text "No files"))
    (expect-handles :file 0 :process 0)))
