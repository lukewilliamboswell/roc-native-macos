; Folders of a drop or a paste come with the files, where the app takes them.
(test "given"
  (steps
    (drop (drop-zone 1) "tests/fixtures/release" "tests/fixtures/outside.txt" "tests/fixtures/none.txt")
    (await-work)
    (expect-visible (text "Got outside.txt, release/, 1 refused"))
    (click (button "List"))
    (await-work)
    (expect-visible (text "a.txt: file of 4"))
    (drop (drop-zone 2) "tests/fixtures/release" "tests/fixtures/outside.txt")
    (await-work)
    (expect-visible (text "Got outside.txt, 1 refused"))
    (copy-files "tests/fixtures/release/sub")
    (press "cmd+v")
    (await-work)
    (expect-visible (text "Got sub/, 0 refused"))
    ; The app still has the folder that it listed.
    (expect-handles :file 0 :folder 2 :listing 0)
    ; What another app promises can only be a file.
    (drop (drop-zone 1) (promise "tests/fixtures/release"))
    (deliver-promise "tests/fixtures/release")
    (await-work)
    (expect-visible (text "Got nothing, 1 refused"))))
