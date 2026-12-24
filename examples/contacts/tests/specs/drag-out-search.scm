; A search hides Ben, who stays selected. He is not in the file, because the person
; didn't see him. Another click right behind the drop changes nothing.
(test "drag-out-search"
  (setup
    (database "book" "tests/fixtures/four.db"))
  (steps
    (await-work)
    (focus (list "Contacts"))
    (select-all)
    (await-work)
    (fill (toolbar-search) "Lisbon")
    (await-work)
    (drag-out (list-row "Ada Bell"))
    (select (list-row "Zoe Young"))
    (await-work)
    (expect-visible (text "Exported Contacts.vcf."))
    (expect-saved-text "Contacts.vcf" "BEGIN:VCARD\r\nVERSION:3.0\r\nFN:Ada Bell\r\nN:Bell;Ada;;;\r\nORG:\r\nEMAIL:\r\nTEL:\r\nADR:;;;Lisbon;;;\r\nNOTE:\r\nEND:VCARD\r\nBEGIN:VCARD\r\nVERSION:3.0\r\nFN:Lin Park\r\nN:Park;Lin;;;\r\nORG:\r\nEMAIL:\r\nTEL:\r\nADR:;;;Lisbon;;;\r\nNOTE:\r\nEND:VCARD\r\nBEGIN:VCARD\r\nVERSION:3.0\r\nFN:Zoe Young\r\nN:Young;Zoe;;;\r\nORG:\r\nEMAIL:\r\nTEL:\r\nADR:;;;Lisbon;;;\r\nNOTE:\r\nEND:VCARD\r\n")))
