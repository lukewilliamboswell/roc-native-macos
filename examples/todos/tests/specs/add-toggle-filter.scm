; Add five tasks, check off two, then look at each filter.
(test "add-toggle-filter"
  (steps
    (await-work)
    (fill (text-field) "Buy milk")
    (press "Tab")
    (expect-focused (button "Add"))
    (click (button "Add"))
    (expect-focused (text-field "New to-do"))
    (expect-text (text-field) "")
    (fill (text-field) "Walk the dog")
    (submit (text-field))
    (fill (text-field) "Read a chapter")
    (submit (text-field))
    (fill (text-field) "Water the plants")
    (submit (text-field))
    (fill (text-field) "Book a haircut")
    (submit (text-field))
    (expect-accessible (button "Add") :role button :label "Add")
    (expect-disabled (button "Clear Completed") true)
    (toggle (checkbox "Buy milk"))
    (toggle (checkbox "Read a chapter"))
    (expect-visible (text "3 of 5 left"))
    (expect-disabled (button "Clear Completed") false)
    (expect-accessibility (window _ :enabled #f
                            (scroll-area :enabled #f
                              (static-text :value "To-Do")
                              (text-field "New to-do" :value "" :focused #t)
                              (button "Add")
                              (radio-group "To-do filter"
                                (radio-button "All" :value 1)
                                (radio-button "Active" :value 0)
                                (radio-button "Done" :value 0))
                              (check-box "Mark all as done" :value 2)
                              (scroll-area :enabled #f
                                (table "To-dos" :rows 5
                                  (unknown :enabled #f
                                    (check-box "Buy milk" :value 1)
                                    (static-text :value "Buy milk")
                                    (button "Remove Buy milk" :help "Remove Buy milk")
                                    (button "Details for Buy milk"))
                                  (unknown :enabled #f
                                    (check-box "Walk the dog" :value 0)
                                    (static-text :value "Walk the dog")
                                    (button "Remove Walk the dog" :help "Remove Walk the dog")
                                    (button "Details for Walk the dog"))
                                  (unknown :enabled #f
                                    (check-box "Read a chapter" :value 1)
                                    (static-text :value "Read a chapter")
                                    (button "Remove Read a chapter" :help "Remove Read a chapter")
                                    (button "Details for Read a chapter"))
                                  (unknown :enabled #f
                                    (check-box "Water the plants" :value 0)
                                    (static-text :value "Water the plants")
                                    (button "Remove Water the plants" :help "Remove Water the plants")
                                    (button "Details for Water the plants"))
                                  (unknown :enabled #f
                                    (check-box "Book a haircut" :value 0)
                                    (static-text :value "Book a haircut")
                                    (button "Remove Book a haircut" :help "Remove Book a haircut")
                                    (button "Details for Book a haircut"))))
                              (static-text :value "3 of 5 left")
                              (button "Clear Completed"))))
    (choose "Done")
    ; The hidden title names the button. Its trash symbol has no separate name.
    (expect-accessible (button "Remove Buy milk") :role button :label "Remove Buy milk" :help "Remove Buy milk")
    (expect-accessible (checkbox "Buy milk") :role check-box :label "Buy milk" :value 1)
    (expect-checked (checkbox "Buy milk") true)
    (expect-checked (checkbox "Read a chapter") true)
    (expect-absent (checkbox "Walk the dog"))
    (expect-dump (window :width 520 :height 640 :background adaptive:fcfdff:181c2c :title-bar over-content :title _ :subtitle "3 items left"
                   (vstack :views 1
                     (vstack :views 2
                       (box :border "sides:0 0 2 0:adaptive:e0626b:d9666f" :fill clear
                         (text "To-Do" :color adaptive:1f2650:e6eaf9 :text-style large-title :weight bold))
                       (vstack :views 5
                         (form :views 1
                           (box :border "sides:0 0 1 0:adaptive:c9d6ef:36405e" :fill clear
                             (hstack :views 2
                               (text-field "" :border none :color adaptive:1f2650:e6eaf9 :tint adaptive:5a62e0:6068e2)
                               (button "Add" :tint adaptive:5a62e0:6068e2))))
                         (vstack :views 2
                           (box :border "sides:0 0 1 0:adaptive:c9d6ef:36405e" :fill clear
                             (vstack :views 2
                               (segmented :items ("All" "Active" "Done") :selected "Done" :tint adaptive:5a62e0:6068e2)
                               (checkbox "Mark all as done" :checked mixed :tint adaptive:5a62e0:6068e2)))
                           (list :rows 2 :with-views 2 :height 414 :visible-from 0 :visible-to 1 :background adaptive:fcfdff:181c2c :border none :grid "solid none" :grid-tint adaptive:c9d6ef:36405e :tint adaptive:5a62e0:6068e2
                             (row :views 4
                               (checkbox "Buy milk" :checked #t :tint adaptive:5a62e0:6068e2)
                               (editable-text "Buy milk" :tint adaptive:5a62e0:6068e2)
                               (tooltip "Remove Buy milk"
                                 (button "Remove Buy milk"))
                               (popover :presentation dismissed
                                 (button "Details for Buy milk")))
                             (row :views 4
                               (checkbox "Read a chapter" :checked #t :tint adaptive:5a62e0:6068e2)
                               (editable-text "Read a chapter" :tint adaptive:5a62e0:6068e2)
                               (tooltip "Remove Read a chapter"
                                 (button "Remove Read a chapter"))
                               (popover :presentation dismissed
                                 (button "Details for Read a chapter")))))
                         (box :border "sides:1 0 0 0:adaptive:c9d6ef:36405e" :fill clear
                           (hstack :views 8
                             (text "3 of 5 left" :color adaptive:59627f:a6b0ce :design monospaced-digits :text-style subheadline)
                             (status-text "" :color adaptive:b3202c:ff9296)
                             (spacer)
                             (button "Clear Completed" :tint adaptive:4149c4:a9b1ff)
                             (edit-command)
                             (edit-command)
                             (paste-text)
                             (edit-command)))
                         (edit-command)
                         (edit-command))))
                   (dock-tile :badge "3")))
    (choose (segmented) "Active")
    (expect-visible (checkbox "Walk the dog"))
    (expect-visible (checkbox "Water the plants"))
    (expect-visible (checkbox "Book a haircut"))
    (expect-absent (checkbox "Buy milk"))
    (expect-absent (checkbox "Read a chapter"))
    (await-work)
    ; At the next launch all of them are there.
    (reload)
    (await-work)
    (expect-text (segmented) "All")
    (expect-checked (checkbox "Buy milk") true)
    (expect-checked (checkbox "Walk the dog") false)
    (expect-visible (text "3 of 5 left"))
    (screenshot "readme")))
