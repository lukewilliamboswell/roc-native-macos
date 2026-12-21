(test "Drive two windows over one store by their titles"
  (setup (local-storage "window-start" "multi"))
  (steps
    (click (within (window "First") (button "Add")))
    (expect-visible (within (window "First") (text "Count: 1")))
    (expect-visible (within (window "Second") (text "Count: 0")))
    (click (within (window "Second") (button "Add")))
    (expect-work (roc-turn = 1))
    (click (within (window "Second") (button "Add")))
    (expect-visible (within (window "First") (text "Count: 1")))
    (expect-visible (within (window "Second") (text "Count: 2")))
    (activate-window (window "First"))
    (expect-visible (within (window "Second") (text "Active: First")))
    (press "cmd+k" :heard true)
    (expect-visible (within (window "Second") (text "Shortcut: First")))
    (activate-window (window "Second"))
    (expect-visible (within (window "First") (text "Active: Second")))
    (press "cmd+k" :heard true)
    (expect-visible (within (window "First") (text "Shortcut: Second")))
    (expect-tree (window "Second")
      (window :width _ :height _ :title "Second"
        (vstack :views 1
          (vstack :views 5
            (button "Add")
            (text "Count: 2")
            (text "Active: Second")
            (text "Shortcut: Second")
            (shortcut)))))
    (close-window (window "First"))
    (expect-work (roc-turn >= 1) (view-remove >= 1))
    (expect-absent (window "First"))
    (expect-visible (button "Add"))
    (expect-dump
      (window :width 320 :height 132 :title "Second"
        (vstack :views 1
          (vstack :views 5
            (button "Add")
            (text "Count: 2")
            (text "Active: Second")
            (text "Shortcut: Second")
            (shortcut)))))
    (close-window (window "Second"))
    (expect-exit)))
