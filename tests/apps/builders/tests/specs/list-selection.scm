(test "list-selection"
  (setup (local-storage "gallery-page" "list-selection"))
  (steps
    (expect-tab-order (list 1))
    (expect-selected (list-row "Controlled row") true)
    (expect-selected (list-row "Refusing row") false)
    (expect-accessibility (window "builders" :enabled #f
                            (scroll-area :enabled #f
                              (scroll-area :enabled #f
                                (table "Selection rows" :focused #t :rows 2
                                  (unknown :enabled #f
                                    (static-text :value "Controlled row"))
                                  (unknown :enabled #f
                                    (static-text :value "Refusing row"))))
                              (static-text :value "Ready"))))
    (expect-tree (list-row "Controlled row") (row :views 1 :selected #t (text "Controlled row")))
    (focus (list 1))
    (select (list-row "Refusing row"))
    (expect-visible (text "Selection refused"))
    (expect-focused (list 1))
    (expect-selected (list-row "Controlled row") true)
    (expect-selected (list-row "Refusing row") false)
    (activate (list-row "Refusing row"))
    (expect-visible (text "Activated Refusing row"))
    (press "Enter")
    (expect-visible (text "Activated Controlled row"))
    (deselect)
    (expect-visible (text "Deselected"))
    (expect-selected (list-row "Controlled row") false)))
