; The theme that a person chose is there again after the app has started anew.
(test "studio"
  (steps
    (press "cmd+3" :heard true)
    (menu "View" "Theme" "Studio")
    (reload)
    (expect-visible (text "Studio. Light or dark as the system"))
    (press "cmd+3" :heard true)
    (screenshot "studio")))
