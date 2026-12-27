; The other three themes, for the sheet that theme-pictures begins.
(test "more theme pictures"
  (setup (local-storage "theme" "Playful"))
  (steps
    (press "cmd+2" :heard true)
    (menu "View" "Appearance" "Light")
    (expect-visible (text "Playful. Light"))
    (screenshot "4-playful")
    (menu "View" "Theme" "Sorbet")
    (expect-visible (text "Sorbet. Light"))
    (screenshot "5-sorbet")
    (menu "View" "Theme" "Retro")
    (expect-visible (text "Retro. Light"))
    (screenshot "6-retro")))
