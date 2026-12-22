; Inspect a million-row table without creating views for offscreen rows.
(test "accessibility"
  (setup
    (local-storage "rows-n" "1000000"))
  (limits
    (mount 1 :mount-or-window 80 :fix "plans/collections/14-bench-a-million-records.md"))
  (steps
    (expect-dump (window :width 560 :height 519
                   (vstack :views 1
                     (vstack :views 3
                       (hstack :views 3
                         (image magnifyingglass)
                         (text-field "")
                         (checkbox "Tick" :checked #f))
                       (list :rows 1000000 :with-views 17 :height 420 :visible-from 0 :visible-to 14
                         (row :views 3
                           (text "alpha alpha 0")
                           (spacer)
                           (text "0" :color secondary-label :design monospaced-digits))
                         (row :views 3
                           (text "bravo alpha 1")
                           (spacer)
                           (text "1" :color secondary-label :design monospaced-digits))
                         (row :views 3
                           (text "charlie alpha 2")
                           (spacer)
                           (text "2" :color secondary-label :design monospaced-digits))
                         (more))
                       (text "No row selected" :color secondary-label :design monospaced-digits :text-style caption1)))))
    (expect-accessibility (window "rows" :enabled #f
                            (scroll-area :enabled #f
                              (text-field "Filter rows" :value "" :focused #t)
                              (check-box "Tick" :value 0)
                              (scroll-area :enabled #f
                                (table "Benchmark rows" :rows 1000000
                                  (unknown :enabled #f
                                    (static-text :value "alpha alpha 0")
                                    (static-text :value "0"))
                                  (unknown :enabled #f
                                    (static-text :value "bravo alpha 1")
                                    (static-text :value "1"))
                                  (unknown :enabled #f
                                    (static-text :value "charlie alpha 2")
                                    (static-text :value "2"))
                                  (unknown :enabled #f
                                    (static-text :value "delta alpha 3")
                                    (static-text :value "3"))
                                  (unknown :enabled #f
                                    (static-text :value "echo alpha 4")
                                    (static-text :value "4"))
                                  (unknown :enabled #f
                                    (static-text :value "foxtrot alpha 5")
                                    (static-text :value "5"))
                                  (unknown :enabled #f
                                    (static-text :value "golf alpha 6")
                                    (static-text :value "6"))
                                  (unknown :enabled #f
                                    (static-text :value "hotel alpha 7")
                                    (static-text :value "7"))
                                  (unknown :enabled #f
                                    (static-text :value "india alpha 8")
                                    (static-text :value "8"))
                                  (unknown :enabled #f
                                    (static-text :value "juliett alpha 9")
                                    (static-text :value "9"))
                                  (unknown :enabled #f
                                    (static-text :value "kilo alpha 10")
                                    (static-text :value "10"))
                                  (unknown :enabled #f
                                    (static-text :value "lima alpha 11")
                                    (static-text :value "11"))
                                  (unknown :enabled #f
                                    (static-text :value "mike alpha 12")
                                    (static-text :value "12"))
                                  (unknown :enabled #f
                                    (static-text :value "november alpha 13")
                                    (static-text :value "13"))
                                  (unknown :enabled #f
                                    (static-text :value "oscar alpha 14")
                                    (static-text :value "14"))
                                  (more))
                                (scroll-bar :value 0
                                  (value-indicator :value 0 :enabled #f)
                                  (button :enabled #f)
                                  (button :enabled #f)
                                  (button :enabled #f)
                                  (button :enabled #f)))
                              (static-text :value "No row selected"))))
    (expect-dump (window :width 560 :height 519
                   (vstack :views 1
                     (vstack :views 3
                       (hstack :views 3
                         (image magnifyingglass)
                         (text-field "")
                         (checkbox "Tick" :checked #f))
                       (list :rows 1000000 :with-views 17 :height 420 :visible-from 0 :visible-to 14
                         (row :views 3
                           (text "alpha alpha 0")
                           (spacer)
                           (text "0" :color secondary-label :design monospaced-digits))
                         (row :views 3
                           (text "bravo alpha 1")
                           (spacer)
                           (text "1" :color secondary-label :design monospaced-digits))
                         (row :views 3
                           (text "charlie alpha 2")
                           (spacer)
                           (text "2" :color secondary-label :design monospaced-digits))
                         (more))
                       (text "No row selected" :color secondary-label :design monospaced-digits :text-style caption1)))))))
