; A link is listed and not followed. Nobody knows what is in a folder that can't be read,
; so what the list names there isn't called missing.
(test "folder-odd"
  (steps
    (window-size 765 900)
    (click (button "Choose Folder…"))
    (folder "tests/fixtures/release" :odd)
    (await-work)
    (expect-visible (text "link"))
    (expect-visible (text "A link, so choose the file that it leads to"))
    (expect-visible (text "One item in the folder can’t be read, so it is not listed here."))
    (expect-visible (text "closed/Hidden.txt"))
    (expect-visible (text "Could not be checked"))
    (expect-absent (menu-button "Actions for link"))
    (expect-visible (text "2 match, 1 not in the list, 2 missing, 2 could not be checked"))))
