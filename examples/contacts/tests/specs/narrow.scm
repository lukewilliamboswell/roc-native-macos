; The sidebar hides by its button and in a narrow window. The group, the search and
; the selection stay.
(test "narrow"
  (steps
    (await-work)
    (select (within (list "Groups") (list-row "Juniper Press")))
    (fill (toolbar-search) "Alma Ruiz")
    (await-work)
    (select (within (list "Contacts") (list-row "Alma Ruiz")))
    (await-work)
    (expect-visible (within (status-bar) (text "1 of 200")))
    (click (toolbar-item "Sidebar"))
    (expect-absent (list "Groups"))
    (click (toolbar-item "Sidebar"))
    (expect-selected (within (list "Groups") (list-row "Juniper Press")) true)
    (window-size 600 480)
    (expect-absent (list "Groups"))
    (expect-visible (within (status-bar) (text "1 of 200")))
    (expect-selected (within (list "Contacts") (list-row "Alma Ruiz")) true)
    (expect-visible (text "Send the updated workshop schedule on Friday."))
    (window-size 1080 620)
    (expect-selected (within (list "Groups") (list-row "Juniper Press")) true)))
