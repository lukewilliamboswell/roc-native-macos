; A copy without Grants.clipboard is refused, and the clipboard stays as it was.
(test "copy without the grant"
  (steps
    (click (button "Copy"))
    (await-work)
    (expect-visible (text "Copy: Err(NotGranted)"))
    (expect-clipboard-types)))
