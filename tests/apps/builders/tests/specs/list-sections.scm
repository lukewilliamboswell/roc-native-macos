; A selected header stays unselected. The real selected item is held
; alongside it. Once the window moves, AppKit must drop the floating row.
(test "section header leaves a windowed list"
  (setup (env "MACOS_GALLERY_PAGE" "list-sections"))
  (steps
    (expect-accessible (list 1) :role table :label "Sectioned rows")
    (expect-accessible (within (list-row "Long section") (text "Long section")) :role static-text :value "Long section")
    (expect-tab-order (list "Sectioned rows"))
    (expect-accessibility (window "builders" :enabled #f
                            (scroll-area :enabled #f
                              (scroll-area :enabled #f
                                (table "Sectioned rows" :focused #t :rows 401
                                  (unknown :enabled #f
                                    (static-text :value "Long section"))
                                  (unknown :enabled #f
                                    (static-text :value "Item 1"))
                                  (unknown :enabled #f
                                    (static-text :value "Item 2"))
                                  (unknown :enabled #f
                                    (static-text :value "Item 3"))
                                  (unknown :enabled #f
                                    (static-text :value "Item 4"))
                                  (unknown :enabled #f
                                    (static-text :value "Item 5"))
                                  (unknown :enabled #f
                                    (static-text :value "Item 6"))
                                  (more))
                                (scroll-bar :value 0
                                  (value-indicator :value 0 :enabled #f)
                                  (button :enabled #f)
                                  (button :enabled #f)
                                  (button :enabled #f)
                                  (button :enabled #f))))))
    (expect-selected (list-row "Long section") false)
    (expect-selected (list-row "Item 1") true)
    (expect-tree (list-row "Long section") (row :views 1 :section #t (text "Long section")))
    (scroll 3)
    (expect-dump (window :width 360 :height 216
                   (vstack :views 1
                     (list :rows 401 :with-views 11 :selected 1 :height 176 :visible-from 3 :visible-to 10 :floating "Long section"
                       (row :views 1
                         (text "Item 3"))
                       (row :views 1
                         (text "Item 4"))
                       (row :views 1
                         (text "Item 5"))
                       (more)))))
    (scroll 300)
    (expect-dump (window :width 360 :height 216
                   (vstack :views 1
                     (list :rows 401 :with-views 8 :height 176 :visible-from 300 :visible-to 307
                       (row :views 1
                         (text "Item 300"))
                       (row :views 1
                         (text "Item 301"))
                       (row :views 1
                         (text "Item 302"))
                       (more)))))))
