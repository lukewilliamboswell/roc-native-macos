; A job opens the file of a row again, and Finder shows it.
(test "folder-in-finder"
  (steps
    (click (button "Choose Folder…"))
    (folder "tests/fixtures/release")
    (await-work)
    (menu-button (menu-button "Actions for docs/Map.txt") "Show in Finder")
    (await-work)
    (expect-shown-in-finder "Map.txt")
    (expect-handles :file 0)))
