; The opening window, and its resize range once the list has a task.
(test "layout"
  (steps
    (await-work)
    (expect-dump (window :width 520 :height 640 :title _ :subtitle "0 items left" _ (dock-tile)))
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
                              (static-text :value "")
                              (button "Clear Completed" :enabled #f))))
    (fill (text-field) "Review the longer task in the larger window")
    (submit (text-field))
    (expect-focused (text-field "New to-do"))
    (window-size 680 620)
    (expect-dump (window :width 680 :height 620 :title _ :subtitle "1 item left"
                   (vstack :views 1
                     (vstack :views 2
                       (text "To-Do" :text-style large-title :weight bold)
                       (vstack :views 5
                         (form :views 1
                           (hstack :views 2
                             (text-field "")
                             (button "Add")))
                         (vstack :views 3
                           (segmented :items ("All" "Active" "Done") :selected "All")
                           (checkbox "Mark all as done" :checked #f)
                           (box :border line:1:separator :fill text-background
                             (list :rows 1 :with-views 1 :height 342 :visible-from 0 :visible-to 0
                               (row :views 4
                                 (checkbox "Review the longer task in the larger window" :checked #f)
                                 (editable-text "Review the longer task in the larger window")
                                 (tooltip "Remove Review the longer task in the larger window"
                                   (button "Remove Review the longer task in the larger window"))
                                 (popover :presentation dismissed
                                   (button "Details for Review the longer task in the larger window"))))))
                         (hstack :views 8
                           (text "1 of 1 left" :color secondary-label :design monospaced-digits :text-style subheadline)
                           (status-text "" :color red)
                           (spacer)
                           (button "Clear Completed" :enabled #f)
                           (edit-command)
                           (edit-command)
                           (paste-text)
                           (edit-command))
                         (edit-command)
                         (edit-command))))
                   (dock-tile :badge "1")))
    (window-size 100 100)
    (expect-dump (window :width 480 :height 500 :title _ :subtitle "1 item left" _ (dock-tile :badge "1")))
    (expect-visible (segmented))
    (await-work)))
