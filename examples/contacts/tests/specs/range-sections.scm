; A range across section headings selects the contacts alone.
(test "range-sections"
  (setup
    (local-storage "contacts" "Contacts 1\n4\n0,1,2,3\nBEGIN:VCARD\nVERSION:3.0\nFN:Ada Bell\nN:Bell;Ada;;;\nADR:;;;Lisbon;;;\nEND:VCARD\nBEGIN:VCARD\nVERSION:3.0\nFN:Ben Hart\nN:Hart;Ben;;;\nADR:;;;Vienna;;;\nEND:VCARD\nBEGIN:VCARD\nVERSION:3.0\nFN:Lin Park\nN:Park;Lin;;;\nADR:;;;Lisbon;;;\nEND:VCARD\nBEGIN:VCARD\nVERSION:3.0\nFN:Zoe Young\nN:Young;Zoe;;;\nADR:;;;Lisbon;;;\nEND:VCARD\n"))
  (steps
    (press-column "name")
    (expect-tree (list-row "H") (row :section #t (text "H" :text-style headline)))
    (select (list-row "Ada Bell"))
    (mark-metrics)
    (select (list-row "Zoe Young") :shift)
    (expect-visible (text "4 contacts selected"))
    (expect-metric-delta-at-most turns 2)
    (expect-selected (list-row "H") false)
    (expect-selected (list-row "Ben Hart") true)))
