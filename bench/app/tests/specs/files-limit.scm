; The page holds 4,096 files. Files past that are counted, and a release
; makes room again.
(test "files-limit"
  (setup
    (local-storage "bench-scenario" "files"))
  (steps
    (files (file-button "Hold files…") "tests/fixtures/note.txt" :times 4098)
    (expect-visible (text "4096 held"))
    (expect-visible (text "2 refused"))
    (expect-handles :file 4096)
    (click (button "Release one"))
    (expect-handles :file 4095)
    (files (file-button "Hold files…") "tests/fixtures/note.txt" "tests/fixtures/note.txt")
    (expect-visible (text "4096 held"))
    (expect-visible (text "1 refused"))
    (click (button "Release all"))
    (expect-handles :file 0)))
