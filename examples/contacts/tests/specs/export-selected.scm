; The menu bar gives the same file as a drag of the selected people.
(test "export-selected"
  (setup
    (database "book" "tests/fixtures/four.db"))
  (steps
    (await-work)
    (select (list-row "Ada Bell"))
    (select (list-row "Zoe Young") :command)
    (await-work)
    (menu "File" "Export Selected…")
    (await-work)
    (save-file-at "some.vcf")
    (await-work)
    (expect-visible (text "Exported some.vcf."))
    (expect-saved-text "some.vcf" "BEGIN:VCARD\r\nVERSION:3.0\r\nFN:Ada Bell\r\nN:Bell;Ada;;;\r\nORG:\r\nEMAIL:\r\nTEL:\r\nADR:;;;Lisbon;;;\r\nNOTE:\r\nEND:VCARD\r\nBEGIN:VCARD\r\nVERSION:3.0\r\nFN:Zoe Young\r\nN:Young;Zoe;;;\r\nORG:\r\nEMAIL:\r\nTEL:\r\nADR:;;;Lisbon;;;\r\nNOTE:\r\nEND:VCARD\r\n")))
