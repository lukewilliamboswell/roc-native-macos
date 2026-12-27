; A link without Grants.open_urls is refused, and nothing opens.
(test "open without the grant"
  (steps
    (click (button "Open"))
    (await-work)
    (expect-visible (text "Open: Err(NotGranted)"))
    (expect-opened)))
