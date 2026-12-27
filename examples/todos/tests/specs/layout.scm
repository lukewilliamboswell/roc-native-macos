; The opening window, and its resize range once the list has a task.
(test "layout"
  (steps
    (await-work)
    (expect-dump (window :width 520 :height 640 :background _ :title-bar over-content :title _ :subtitle "0 items left" _ (dock-tile)))
    (expect-tab-order (text-field "New to-do") (button "Add") (segmented))
    (expect-accessibility (window _ :enabled #f
                            (scroll-area :enabled #f
                              (static-text :value "To-Do")
                              (text-field "New to-do" :value "" :focused #t)
                              (button "Add")
                              (radio-group "To-do filter"
                                (radio-button "All" :value 1)
                                (radio-button "Active" :value 0)
                                (radio-button "Done" :value 0))
                              (check-box "Mark all as done" :value 0 :enabled #f)
                              (static-text :value "Nothing to do")
                              (static-text :value "Add a task above to start your list.")
                              (static-text :value "0 of 0 left")
                              (button "Clear Completed" :enabled #f))))
    (fill (text-field) "Review the longer task in the larger window")
    (submit (text-field))
    (expect-focused (text-field "New to-do"))
    (window-size 680 620)
    (expect-dump (window :width 680 :height 620 :background adaptive:fcfdff:181c2c :title-bar over-content :title _ :subtitle "1 item left"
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
                               (segmented :items ("All" "Active" "Done") :selected "All" :tint adaptive:5a62e0:6068e2)
                               (checkbox "Mark all as done" :checked #f :tint adaptive:5a62e0:6068e2)))
                           (list :rows 1 :with-views 1 :height 394 :visible-from 0 :visible-to 0 :background adaptive:fcfdff:181c2c :border none :grid "solid none" :grid-tint adaptive:c9d6ef:36405e :tint adaptive:5a62e0:6068e2
                             (row :views 4
                               (checkbox "Review the longer task in the larger window" :checked #f :tint adaptive:5a62e0:6068e2)
                               (editable-text "Review the longer task in the larger window" :tint adaptive:5a62e0:6068e2)
                               (tooltip "Remove Review the longer task in the larger window"
                                 (button "Remove Review the longer task in the larger window"))
                               (popover :presentation dismissed
                                 (button "Details for Review the longer task in the larger window")))))
                         (box :border "sides:1 0 0 0:adaptive:c9d6ef:36405e" :fill clear
                           (hstack :views 8
                             (text "1 of 1 left" :color adaptive:59627f:a6b0ce :design monospaced-digits :text-style subheadline)
                             (status-text "" :color adaptive:b3202c:ff9296)
                             (spacer)
                             (button "Clear Completed" :tint adaptive:4149c4:a9b1ff :enabled #f)
                             (edit-command)
                             (edit-command)
                             (paste-text)
                             (edit-command)))
                         (edit-command)
                         (edit-command))))
                   (dock-tile :badge "1")))
    (window-size 100 100)
    (expect-dump (window :width 480 :height 500 :background _ :title-bar over-content :title _ :subtitle "1 item left" _ (dock-tile :badge "1")))
    (expect-visible (segmented))
    (await-work)))
