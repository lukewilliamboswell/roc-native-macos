; The people who are selected when a drag begins leave as one vCard, whatever the
; person selects or deletes afterwards. A pressed person who isn't selected goes alone.
(test "drag-out"
  (setup
    (database "book" "tests/fixtures/four.db"))
  (steps
    (await-work)
    (select (list-row "Ada Bell"))
    (await-work)
    (drag-out (list-row "Ben Hart") :cancel)
    (await-work)
    (expect-no-saved-file "Contacts.vcf")
    (drag-out (list-row "Ben Hart"))
    (await-work)
    (expect-visible (text "Exported Contacts.vcf."))
    (expect-selected (list-row "Ada Bell") true)
    (expect-saved-text "Contacts.vcf" "BEGIN:VCARD\r\nVERSION:3.0\r\nFN:Ben Hart\r\nN:Hart;Ben;;;\r\nORG:\r\nEMAIL:\r\nTEL:\r\nADR:;;;Vienna;;;\r\nNOTE:\r\nEND:VCARD\r\n")
    ; The file is there already, and nobody replaces it.
    (drag-out (list-row "Ada Bell"))
    (await-work)
    (expect-visible (text "The contacts could not be written there. Drop them in another folder."))))
