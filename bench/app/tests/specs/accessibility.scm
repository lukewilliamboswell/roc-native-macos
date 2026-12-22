; Inspect a million-row table without creating views for offscreen rows.
(test "accessibility"
  (setup
    (local-storage "bench-scenario" "list")
    (local-storage "bench-size" "1000000"))
  (limits
    (mount 1 :mount-or-window 42 :fix "plans/collections/14-bench-a-million-records.md"))
  (steps
    (expect-dump (window :width 900 :height 640 :scheme light :title "Bench"
                   (vstack :views 1
                     (vstack :views 2
                       (hstack :views 8
                         (button "Change one")
                         (button "Change tenth")
                         (button "Change all")
                         (button "Reorder")
                         (button "Filter")
                         (button "Toggle")
                         (button "Open")
                         (button "Switch appearance"))
                       (vstack :views 3
                         (hstack :views 2
                           (text-field "")
                           (checkbox "Tick" :checked #f))
                         (list :rows 1000000 :with-views 21 :height 507 :visible-from 0 :visible-to 20
                           (row :views 3
                             (text "Item 0")
                             (spacer)
                             (text "0" :design monospaced-digits))
                           (row :views 3
                             (text "Item 1")
                             (spacer)
                             (text "0" :design monospaced-digits))
                           (row :views 3
                             (text "Item 2")
                             (spacer)
                             (text "0" :design monospaced-digits))
                           (more))
                         (text "None selected"))))))
    (expect-accessibility (window "Bench" :enabled #f
                            (scroll-area :enabled #f
                              (button "Change one")
                              (button "Change tenth")
                              (button "Change all")
                              (button "Reorder")
                              (button "Filter")
                              (button "Toggle")
                              (button "Open")
                              (button "Switch appearance")
                              (text-field "Filter rows" :value "" :focused #t)
                              (check-box "Tick" :value 0)
                              (scroll-area :enabled #f
                                (table "Bench rows" :rows 1000000
                                  (unknown :enabled #f
                                    (static-text :value "Item 0")
                                    (static-text :value "0"))
                                  (unknown :enabled #f
                                    (static-text :value "Item 1")
                                    (static-text :value "0"))
                                  (unknown :enabled #f
                                    (static-text :value "Item 2")
                                    (static-text :value "0"))
                                  (unknown :enabled #f
                                    (static-text :value "Item 3")
                                    (static-text :value "0"))
                                  (unknown :enabled #f
                                    (static-text :value "Item 4")
                                    (static-text :value "0"))
                                  (unknown :enabled #f
                                    (static-text :value "Item 5")
                                    (static-text :value "0"))
                                  (unknown :enabled #f
                                    (static-text :value "Item 6")
                                    (static-text :value "0"))
                                  (unknown :enabled #f
                                    (static-text :value "Item 7")
                                    (static-text :value "0"))
                                  (unknown :enabled #f
                                    (static-text :value "Item 8")
                                    (static-text :value "0"))
                                  (unknown :enabled #f
                                    (static-text :value "Item 9")
                                    (static-text :value "0"))
                                  (unknown :enabled #f
                                    (static-text :value "Item 10")
                                    (static-text :value "0"))
                                  (unknown :enabled #f
                                    (static-text :value "Item 11")
                                    (static-text :value "0"))
                                  (unknown :enabled #f
                                    (static-text :value "Item 12")
                                    (static-text :value "0"))
                                  (unknown :enabled #f
                                    (static-text :value "Item 13")
                                    (static-text :value "0"))
                                  (unknown :enabled #f
                                    (static-text :value "Item 14")
                                    (static-text :value "0"))
                                  (unknown :enabled #f
                                    (static-text :value "Item 15")
                                    (static-text :value "0"))
                                  (unknown :enabled #f
                                    (static-text :value "Item 16")
                                    (static-text :value "0"))
                                  (unknown :enabled #f
                                    (static-text :value "Item 17")
                                    (static-text :value "0"))
                                  (unknown :enabled #f
                                    (static-text :value "Item 18")
                                    (static-text :value "0"))
                                  (unknown :enabled #f
                                    (static-text :value "Item 19")
                                    (static-text :value "0"))
                                  (unknown :enabled #f
                                    (static-text :value "Item 20")
                                    (static-text :value "0"))
                                  (more))
                                (scroll-bar :value 0
                                  (value-indicator :value 0 :enabled #f)
                                  (button :enabled #f)
                                  (button :enabled #f)
                                  (button :enabled #f)
                                  (button :enabled #f)))
                              (static-text :value "None selected"))))
    (expect-dump (window :width 900 :height 640 :scheme light :title "Bench"
                   (vstack :views 1
                     (vstack :views 2
                       (hstack :views 8
                         (button "Change one")
                         (button "Change tenth")
                         (button "Change all")
                         (button "Reorder")
                         (button "Filter")
                         (button "Toggle")
                         (button "Open")
                         (button "Switch appearance"))
                       (vstack :views 3
                         (hstack :views 2
                           (text-field "")
                           (checkbox "Tick" :checked #f))
                         (list :rows 1000000 :with-views 21 :height 507 :visible-from 0 :visible-to 20
                           (row :views 3
                             (text "Item 0")
                             (spacer)
                             (text "0" :design monospaced-digits))
                           (row :views 3
                             (text "Item 1")
                             (spacer)
                             (text "0" :design monospaced-digits))
                           (row :views 3
                             (text "Item 2")
                             (spacer)
                             (text "0" :design monospaced-digits))
                           (more))
                         (text "None selected"))))))))
