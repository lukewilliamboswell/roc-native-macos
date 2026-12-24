; Command-O opens the panel. Command-L selects Expected. Return saves.
(test "keyboard"
  (setup (worker-pool 1))
  (steps
    (press "cmd+o" :heard true)
    (files "tests/fixtures/Guide.txt")
    (await-work)
    (press "cmd+l" :heard true)
    (expect-focused (text-field "Expected SHA-256"))
    (fill (text-field "Expected SHA-256") "db63d1790f91ee7b4a53c5ddbe554d5338f089c478f8a0a4432c0d2e03d9e55c")
    (await-work)
    (expect-tab-order (file-button "Check Signature…") (button "Choose Folder…") (file-button "Choose Files…") (text-field "Expected SHA-256") (checkbox "Only problems") (list "Results") (button "Copy SHA-256 of Guide.txt") (button "Clear") (button "Save Report…"))
    (expect-accessibility (window "checksum" :enabled #f
                            (scroll-area :enabled #f
                              (static-text :value "Checksum")
                              (button "Check Signature…")
                              (button "Choose Folder…")
                              (button "Choose Files…")
                              (static-text :value "Drop downloads, a folder or a SHA256SUMS file here")
                              (static-text :value "Or paste the publisher’s SHA-256 below to check a single download.")
                              (static-text :value "Expected")
                              (text-field "Expected SHA-256" :value "db63d1790f91ee7b4a53c5ddbe554d5338f089c478f8a0a4432c0d2e03d9e55c" :focused #t)
                              (check-box "Only problems" :value 0)
                              (scroll-area :enabled #f
                                (table "Results" :rows 1
                                  (unknown :enabled #f
                                    (static-text :value "Guide.txt")
                                    (static-text :value "43 bytes")
                                    (static-text :value "✓")
                                    (static-text :value "Matches")
                                    (static-text :value "db63d1790f91ee7b4a53c5ddbe554d5338f089c478f8a0a4432c0d2e03d9e55c")
                                    (button "Copy SHA-256 of Guide.txt" :help "Copy this digest"))))
                              (static-text :value "1 matches")
                              (static-text :value "")
                              (button "Clear")
                              (button "Save Report…")
                              (static-text :value ""))))
    (press "Enter")
    (await-work)
    (save-file-at "Checksums.csv")
    (await-work)
    (expect-visible (text "Saved Checksums.csv."))))
