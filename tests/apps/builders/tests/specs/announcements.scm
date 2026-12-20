(test "announcements"
  (setup (local-storage "gallery-page" "announcements"))
  (steps
    (expect-dump (window :width _ :height _
      (vstack :views 1
        (vstack :views 3
          (status-text "Sample 0")
          (button "Change text")
          (button "Speak again")))))
    (expect-accessible (text "Sample 0") :role static-text :value "Sample 0")
    (expect-announcement 1 "Sample 0" :politeness assertive)
    (expect-announcements 1)
    (click (button "Change text"))
    (expect-visible (text "Sample 1"))
    (expect-announcements 1)
    (click (button "Speak again"))
    (expect-announcement 2 "Sample 1" :politeness assertive)
    (expect-announcements 2)
    (click (button "Speak again"))
    (expect-announcement 3 "Sample 1" :politeness assertive)
    (expect-announcements 3)))
