; Entries come in the order of the disk. Hidden ones are counted or listed.
(test "listing"
  (steps
    (click (button "Choose Folder…"))
    (folder "tests/fixtures/release")
    (expect-visible (text "Chose release"))
    (click (button "List"))
    (await-work)
    (expect-visible (text "Listed"))
    (expect-visible (text "a.txt: file of 4"))
    (expect-visible (text "sub: folder"))
    (expect-visible (text "1 hidden, 0 unreadable"))
    (expect-absent (text ".hidden: file of 5, hidden"))
    (click (button "List All"))
    (await-work)
    (expect-visible (text ".hidden: file of 5, hidden"))
    (expect-visible (text "0 hidden, 0 unreadable"))
    (expect-handles :folder 1 :listing 0)))
