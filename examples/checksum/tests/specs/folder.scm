; A folder is compared with the list at its top, which names files by their paths. What
; the list names and the folder lacks is missing, and a file that nobody lists is no match.
(test "folder"
  (setup (worker-pool 1))
  (steps
    (press "shift+cmd+o" :heard true)
    (folder "tests/fixtures/release")
    (await-work)
    (expect-visible (text "Comparing file names with SHA256SUMS."))
    (expect-visible (text "2 match, 1 not in the list, 3 missing"))
    (expect-visible (text "docs/Map.txt"))
    (expect-visible (text "docs/Gone.txt"))
    (expect-visible (text "Not in the list"))
    (expect-visible (text "Missing" 3))
    ; A file that is dropped goes by its name alone, and the folder lacks it still.
    (drop "tests/fixtures/Map.txt")
    (await-work)
    (expect-visible (text "2 match, 1 not in the list, 1 listed with different digests, 3 missing"))
    (fill (text-field "Expected SHA-256") "db63d1790f91ee7b4a53c5ddbe554d5338f089c478f8a0a4432c0d2e03d9e55c")
    (await-work)
    (expect-visible (text "1 matches, 3 do not match"))
    (expect-absent (text "Missing"))
    (expect-handles :file 0 :folder 1 :listing 0)
    (click (button "Clear"))
    (await-work)
    (expect-handles :folder 0)
    (expect-visible (text "No files"))))
