(test "header request refused"
  (setup (local-storage "gallery-page" "list-sort-refused"))
  (steps
    (expect-sort "full name" ascending)
    (press-column "note")
    (expect-sort "full name" ascending)
    (expect-visible (text "No request"))
    (press-column "full name")
    (expect-sort "full name" ascending)
    (expect-visible (text "Declined descending full name"))
    (expect-accessibility (window "builders" :enabled #f
                            (scroll-area :enabled #f
                              (scroll-area :enabled #f
                                (table "Requests" :focused #t :rows 1
                                  (group :enabled #f
                                    (button "Name" :sort ascending)
                                    (button "Note"))
                                  (unknown :enabled #f
                                    (static-text :value "Ada")
                                    (static-text :value "First"))))
                              (static-text :value "Declined descending full name"))))
    (expect-visible (within (list-row 1) (text "Ada")))))
