; A print without Grants.print is refused before a panel opens.
(test "print without the grant"
  (steps
    (click (button "Print"))
    (await-work)
    (expect-visible (text "Print: Err(NotGranted)"))))
