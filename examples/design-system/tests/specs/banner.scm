; Only Playful has colours that move behind the title of the page.
; They stand still with Reduce Motion, and leave with the theme.
(test "banner"
  (steps
    (expect-surfaces :shown 0 :ticking 0)
    (menu "View" "Theme" "Playful")
    (expect-surfaces :shown 1 :ticking 1)
    (expect-visible (text "Keep a palette of your own, and find each control in a tree."))
    (press "cmd+4" :heard true)
    (expect-surfaces :shown 1 :ticking 1)
    (set-media "(prefers-reduced-motion: reduce)" true)
    (expect-surfaces :shown 1 :ticking 0)
    (set-media "(prefers-reduced-motion: reduce)" false)
    (expect-surfaces :shown 1 :ticking 1)
    (menu "View" "Theme" "Paper")
    (expect-surfaces :shown 0 :ticking 0)))
