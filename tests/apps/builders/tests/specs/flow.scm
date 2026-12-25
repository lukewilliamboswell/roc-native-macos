(test "flow layouts"
  (setup
    (local-storage "gallery-page" "flow"))
  (steps
    (window-size 760 460)
    (expect-dump (window :width _ :height _
      (vstack :views 1
        (vstack :views 7
          (wrap :lines 1 _ _ _ (shortcut))
          (grid :columns 3
            _
            (shortcut)
            (text "Grid card" :frame (242 0 _ _))
            (text "Another card" :frame (485 0 _ _)))
          (wrap :lines 2
            (box :frame (6 6 238 15))
            (box :frame (85 29 80 12)))
          (wrap :lines 1
            (box :frame (0 0 80 30))
            (box :frame (88 9 80 12)))
          (wrap :lines 0)
          (grid :columns 4)
          (wrap :lines 2
            (text _ :frame (0 0 720 _))
            (grid :columns 3 :frame (0 _ 720 _) _ _))))))
    (expect-tab-order (text-field "Tag name") (button "Apply tag") (button "First card"))
    (expect-accessible (text-field "Tag name") :role text-field)
    (expect-accessible (button "Apply tag") :role button :label "Apply tag")
    (expect-accessible (button "First card") :role button :label "First card")
    (expect-accessibility (window "builders" :enabled #f
                            (scroll-area :enabled #f
                              (text-field "Tag name" :value "" :focused #t)
                              (button "Apply tag")
                              (static-text :value "0")
                              (button "First card")
                              (static-text :value "Grid card")
                              (static-text :value "Another card")
                              (static-text :value "This heading uses all the available width. Its text takes several lines in a narrow window.")
                              (static-text :value "Nested card")
                              (static-text :value "Second nested card"))))
    (focus (text-field "Tag name"))
    (fill (text-field "Tag name") "Climbing")
    (window-size 580 460)
    (expect-dump (window :width _ :height _
      (vstack :views 1
        (vstack :views 7
          (wrap :lines 2 _ _ _ (shortcut))
          (grid :columns 2 _ (shortcut) _ _)
          _ _ _ _
          (wrap :lines 2
            (text _ :frame (0 0 540 _))
            (grid :columns 2 :frame (0 _ 540 _) _ _))))))
    (expect-focused (text-field "Tag name"))
    (window-size 360 460)
    (expect-dump (window :width _ :height _
      (vstack :views 1
        (vstack :views 7
          (wrap :lines 3 _ _ _ (shortcut))
          (grid :columns 1 _ (shortcut) _ _)
          _ _ _ _
          (wrap :lines 2
            (text _ :frame (0 0 320 _))
            (grid :columns 1 :frame (0 _ 320 _) _ _))))))
    (expect-focused (text-field "Tag name"))
    (expect-accessible (text "Second nested card") :role static-text :value "Second nested card")
    (window-size 760 460)
    (expect-dump (window :width _ :height _
      (vstack :views 1
        (vstack :views 7
          (wrap :lines 1 _ _ _ (shortcut))
          (grid :columns 3
            _
            (shortcut)
            (text "Grid card" :frame (242 0 _ _))
            (text "Another card" :frame (485 0 _ _)))
          _ _ _ _
          (wrap :lines 2
            (text _ :frame (0 0 720 _))
            (grid :columns 3 :frame (0 _ 720 _) _ _))))))
    (expect-focused (text-field "Tag name"))
    (expect-tab-order (text-field "Tag name") (button "Apply tag") (button "First card"))
    (expect-text-range (text-field "Tag name") 8 8)
    (press "x")
    (expect-text (text-field "Tag name") "Climbingx")
    (click (button "Apply tag"))
    (expect-text (text "1") "1")
    (press "cmd+n")
    (expect-text (text "2") "2")
    (press "cmd+k")
    (expect-text (text "0") "0")))
