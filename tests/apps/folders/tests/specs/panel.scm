; The panel for a folder closes without a choice, and covers the window until then.
(test "panel"
  (steps
    (click (button "Choose Folder…"))
    (cancel-files)
    (expect-visible (text "Canceled"))
    (click (button "Choose Folder…"))
    (folder "tests/fixtures/release")
    (expect-visible (text "Chose release"))))
