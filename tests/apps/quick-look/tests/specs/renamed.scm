; A file that was renamed since the app got it is found.
(test "renamed"
  (steps
    (scratch-file "tests/fixtures/hello.txt")
    (files (file-button "Choose Files…") "tests/fixtures/point.png" "tests/fixtures/hello.txt")
    (rename-scratch "tests/fixtures/hello.txt" "renamed.txt")
    (focus (list "Files"))
    (press " ")
    (await-work)
    (press "ArrowDown")
    (await-work)
    (expect-quick-look "renamed.txt")
    (close-quick-look)
    (expect-visible (text "List 1: Ok(Closed)"))))
