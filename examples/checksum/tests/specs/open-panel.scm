; File > Open… and Command-O ask for files in a panel, which a person can also cancel.
(test "open-panel"
  (setup (worker-pool 1))
  (steps
    (menu "File" "Open…")
    (expect-menu-bar :contains (menu-bar (menu "File" (item "Open…" :key "cmd+o" :enabled #f) (item "Close Window" :key "cmd+w"))))
    (cancel-files)
    (expect-visible (text "Choose a file to see its SHA-256 digest."))
    ; Cancel, and then two presses before the panel is there, which open one.
    (at-once (press "cmd+o") (press "cmd+o"))
    (files "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt")
    (await-work)
    (expect-visible (text "0 of 2 match"))
    ; No other panel waits, so this is the drop zone's.
    (drop "tests/fixtures/Guide.txt")
    (await-work)
    (expect-visible (text "0 of 3 match"))
    ; A folder is no file, and the app says so.
    (press "cmd+o" :heard true)
    (files "tests/fixtures")
    (await-work)
    (expect-visible (text "0 of 3 match"))
    (expect-visible (text "Could not open one item. Add files, not folders, and at most 4,096 files at once."))))
