(test "no-match"
  (steps
    (await-work)
    (fill (toolbar-search) "No Such Contact")
    (await-work)
    (expect-visible (text "No contacts match “No Such Contact”"))
    (expect-visible (text "0 of 200"))
    (clear (toolbar-search))
    (await-work)
    (expect-absent (text "No contacts match “No Such Contact”"))
    (expect-visible (text "200 of 200"))))
