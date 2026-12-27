(test "visible control labels are linked titles"
  (setup (local-storage "gallery-page" "visible-labels"))
  (steps
    (expect-accessible (text-field "Internal") :role text-field :label "Internal" :value "hidden")
    (expect-absent (text "Internal"))
    (expect-visible (text "Name"))
    (expect-tab-order (text-field "Internal") (text-field "Name") (text-area "Notes")
      (secure-field "Password") (slider "Volume") (button "Rename") (button "Blank"))
    (expect-accessible (text-field "Name") :role text-field :label "Name" :value "Ada" :help "Extra help")
    (expect-accessible (text-area "Notes") :role text-area :label "Notes" :value "Draft" :help "Notes help")
    (expect-tree (secure-field "Password") (secure-field "Password" :filled #t))
    (expect-tree (progress "Export") (progress "Export" 2/3))
    (expect-accessible (slider "Volume") :role slider :label "Volume" :value 4)
    (expect-dump (window :width 360 :height 380
                   (vstack :views 1
                     (vstack :views 9
                       (text-field "hidden")
                       (tooltip "Extra help"
                         (labeled "Name" :placement leading
                           (text-field "Ada")))
                       (tooltip "Notes help"
                         (labeled "Notes" :placement above
                           (text-area "Draft")))
                       (labeled "Password" :placement above
                         (secure-field "Password" :filled #t))
                       (labeled "Export" :placement leading
                         (progress "Export" 2/3))
                       (labeled "Volume" :placement above
                         (slider :value 4.0))
                       (button "Rename")
                       (button "Blank")
                       (shortcut)))))
    (expect-accessibility (window "builders" :enabled #f
                            (scroll-area :enabled #f
                              (text-field "Internal" :value "hidden" :focused #t)
                              (text-field "Name" :value "Ada" :help "Extra help")
                              (scroll-area :help "Notes help" :enabled #f
                                (text-area "Notes" :value "Draft" :help "Notes help" :enabled #f)
                                (scroll-bar :value 0 :enabled #f))
                              (text-field "Password")
                              (progress-indicator "Export" :value 0.6666666666666666 :enabled #f)
                              (slider "Volume" :value 4
                                (value-indicator :value 4 :enabled #f))
                              (button "Rename")
                              (button "Blank"))))
    (press "cmd+e")
    (expect-focused (text-area "Notes"))
    (focus (text-field "Name"))
    (click (button "Rename"))
    (expect-focused (text-field "  Display name  "))
    (expect-absent (text "Name"))
    (expect-absent (text-field "Name"))
    (expect-visible (text "  Display name  "))
    (expect-accessible (text-field "  Display name  ") :label "  Display name  " :value "Ada" :help "Updated help")
    (expect-accessibility (window "builders" :enabled #f
                            (scroll-area :enabled #f
                              (text-field "Internal" :value "hidden")
                              (text-field "  Display name  " :value "Ada" :help "Updated help" :focused #t)
                              (scroll-area :help "Notes help" :enabled #f
                                (text-area "Notes" :value "Draft" :help "Notes help" :enabled #f)
                                (scroll-bar :value 0 :enabled #f))
                              (text-field "Password")
                              (progress-indicator "Export" :value 0.6666666666666666 :enabled #f)
                              (slider "Volume" :value 4
                                (value-indicator :value 4 :enabled #f))
                              (button "Rename")
                              (button "Blank"))))
    (click (button "Blank"))
    (expect-absent (text "  Display name  "))
    (expect-absent (text-field "  Display name  "))
    (expect-accessibility (window "builders" :enabled #f
                            (scroll-area :enabled #f
                              (text-field "Internal" :value "hidden")
                              (text-field :value "Ada" :focused #t)
                              (scroll-area :help "Notes help" :enabled #f
                                (text-area "Notes" :value "Draft" :help "Notes help" :enabled #f)
                                (scroll-bar :value 0 :enabled #f))
                              (text-field "Password")
                              (progress-indicator "Export" :value 0.6666666666666666 :enabled #f)
                              (slider "Volume" :value 4
                                (value-indicator :value 4 :enabled #f))
                              (button "Rename")
                              (button "Blank"))))))
