; A job opens the file of a row again, and Finder shows it.
(test "folder-in-finder"
  (steps
    (click (button "Choose Folder…"))
    (folder "tests/fixtures/release")
    (await-work)
    (click (button "Show docs/Map.txt in Finder"))
    (await-work)
    (expect-shown-in-finder "Map.txt")
    (expect-handles :file 0)))
