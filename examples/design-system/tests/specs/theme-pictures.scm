; Themes can be chosen from the menu. The manual shows these pictures and those of theme-pictures-more on one sheet.
(test "theme pictures"
  (steps
    (press "cmd+2" :heard true)
    (menu "View" "Appearance" "Light")
    (screenshot "1-system")
    (menu "View" "Theme" "Studio")
    (menu "View" "Appearance" "Dark")
    (expect-visible (text "Studio. Dark"))
    (screenshot "2-studio")
    (menu "View" "Appearance" "Light")
    (menu "View" "Theme" "Paper")
    (expect-visible (text "Paper. Light"))
    (screenshot "3-paper")))
