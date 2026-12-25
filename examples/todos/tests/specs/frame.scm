(test "remember the to-do window size across a reload"
  (setup (screen-size 1100 820))
  (steps
    (await-work)
    (expect-dump (window :width 520 :height 640 :background _ :title-bar over-content :title _ :subtitle "0 items left" _ (dock-tile)))
    (window-size 650 710)
    (move-window 90 40)
    (await-work)
    (reload)
    (await-work)
    (expect-dump (window :width 650 :height 710 :background _ :title-bar over-content :title _ :subtitle "0 items left" _ (dock-tile)))
    (expect-visible (text-field "New to-do"))))
