; A save without Grants.files is refused before a panel opens.
(test "save without the grant"
  (steps
    (click (button "Save"))
    (await-work)
    (expect-visible (text "Not saved: NotGranted"))))
