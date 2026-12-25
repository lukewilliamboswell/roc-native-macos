; The designs of the font and the looks of a symbol, in light and in dark.
(test "looks"
  (steps
    (menu "View" "Appearance" "Light")
    (press "cmd+8" :heard true)
    (expect-tree (text "01:11.47" 2) (text "01:11.47" :design rounded-monospaced-digits :text-style title3))
    (expect-tree (image 5) _)
    (screenshot "light")
    (menu "View" "Appearance" "Dark")
    (screenshot "dark")))
