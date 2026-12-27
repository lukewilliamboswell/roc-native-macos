; File > Open… and Command-O ask for files in a panel, which a person can also cancel.
(test "open-panel"
  (setup (worker-pool 1))
  (steps
    (menu "File" "Open…")
    (expect-menu-bar :contains (menu-bar (menu "File" (item "Open…" :key "cmd+o" :enabled #f) (item "Open Folder…" :key "shift+cmd+o" :enabled #f) (item "Close Window" :key "cmd+w"))))
    (cancel-files)
    (expect-visible (text "No files to show. Choose files or a folder to see their SHA-256 digests."))
    ; Cancel, and then two presses before the panel is there, which open one.
    (at-once (press "cmd+o") (press "cmd+o"))
    (files "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt")
    (await-work)
    (expect-visible (text "2 wait for a digest"))
    ; No other panel waits, so this is the drop zone's.
    (drop "tests/fixtures/Guide.txt")
    (await-work)
    (expect-visible (text "3 wait for a digest"))
    ; A folder is no file, and the app says so.
    (press "cmd+o" :heard true)
    (files "tests/fixtures")
    (await-work)
    (expect-visible (text "3 wait for a digest"))
    (expect-visible (text "One item did not arrive or could not be opened. Add at most 4,096 files at once. Drop a folder here, or use Choose Folder."))))
