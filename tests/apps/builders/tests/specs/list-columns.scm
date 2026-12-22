(test "all native table styles mount named columns"
  (setup (local-storage "gallery-page" "list-columns"))
  (steps
    (expect-tab-order (list 1) (list 2) (list 3) (list 4) (list 5))
    (expect-accessible (list 1) :role table)
    (expect-accessibility (window "builders" :enabled #f
                            (scroll-area :enabled #f
                              (scroll-area :enabled #f
                                (table "Automatic columns" :focused #t :rows 1
                                  (group :enabled #f
                                    (button "Item")
                                    (button "Value"))
                                  (unknown :enabled #f
                                    (static-text :value "Locked column")
                                    (static-text :value "Value column")))
                                (scroll-bar :value 0
                                  (value-indicator :value 0 :enabled #f)
                                  (button :enabled #f)
                                  (button :enabled #f)
                                  (button :enabled #f)
                                  (button :enabled #f)))
                              (scroll-area :enabled #f
                                (table "Inset columns" :rows 1
                                  (group :enabled #f
                                    (button "Item")
                                    (button "Value"))
                                  (unknown :enabled #f
                                    (static-text :value "Locked column")
                                    (static-text :value "Value column")))
                                (scroll-bar :value 0
                                  (value-indicator :value 0 :enabled #f)
                                  (button :enabled #f)
                                  (button :enabled #f)
                                  (button :enabled #f)
                                  (button :enabled #f)))
                              (scroll-area :enabled #f
                                (table "FullWidth columns" :rows 1
                                  (group :enabled #f
                                    (button "Item")
                                    (button "Value"))
                                  (unknown :enabled #f
                                    (static-text :value "Locked column")
                                    (static-text :value "Value column")))
                                (scroll-bar :value 0
                                  (value-indicator :value 0 :enabled #f)
                                  (button :enabled #f)
                                  (button :enabled #f)
                                  (button :enabled #f)
                                  (button :enabled #f)))
                              (scroll-area :enabled #f
                                (table "Plain columns" :rows 1
                                  (group :enabled #f
                                    (button "Item")
                                    (button "Value"))
                                  (unknown :enabled #f
                                    (static-text :value "Locked column")
                                    (static-text :value "Value column")))
                                (scroll-bar :value 0
                                  (value-indicator :value 0 :enabled #f)
                                  (button :enabled #f)
                                  (button :enabled #f)
                                  (button :enabled #f)
                                  (button :enabled #f)))
                              (scroll-area :enabled #f
                                (table "SourceList columns" :rows 1
                                  (group :enabled #f
                                    (button "Item")
                                    (button "Value"))
                                  (unknown :enabled #f
                                    (static-text :value "Locked column")
                                    (static-text :value "Value column")))
                                (scroll-bar :value 0
                                  (value-indicator :value 0 :enabled #f)
                                  (button :enabled #f)
                                  (button :enabled #f)
                                  (button :enabled #f)
                                  (button :enabled #f))))))
    (expect-visible (within (list 1) (text "Locked column")))
    (expect-visible (within (list 2) (text "Locked column")))
    (expect-visible (within (list 3) (text "Locked column")))
    (expect-visible (within (list 4) (text "Locked column")))
    (expect-visible (within (list 5) (text "Locked column")))))
