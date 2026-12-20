(test "no-match"
  (steps
    (fill (search-field "Search contacts") "No Such Contact")
    (expect-visible (text "No contacts match “No Such Contact”"))
    (expect-visible (text "0 of 200"))
    (clear (search-field "Search contacts"))
    (expect-absent (text "No contacts match “No Such Contact”"))
    (expect-visible (text "200 of 200"))))
