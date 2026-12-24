; The menu of a row shows its file in Quick Look. Another row's file takes its place, and
; Clear closes the panel.
(test "quick-look"
  (expect-jobs :cancelled 2)
  (steps
    (click (button "Choose Folder…"))
    (folder "tests/fixtures/release")
    (await-work)
    (menu-button (menu-button "Actions for docs/Map.txt") "Quick Look")
    (await-work)
    (expect-quick-look "Map.txt")
    (menu-button (menu-button "Actions for Guide.txt") "Quick Look")
    (await-work)
    (expect-quick-look "Guide.txt")
    (expect-handles :file 1)
    (close-quick-look)
    (expect-quick-look)
    (expect-handles :file 0)
    (menu-button (menu-button "Actions for Guide.txt") "Quick Look")
    (await-work)
    (click (button "Clear"))
    (expect-quick-look)
    (expect-handles :file 0)))
