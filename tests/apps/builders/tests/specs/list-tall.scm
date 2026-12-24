; The list opens with fewer rows than the window shows. The others come by
; themselves, and also while the user scrolls on.
(test "a list that shows more rows than it gets at first"
  (setup
    (local-storage "gallery-page" "list-tall")
    (screen-size 1200 1700))
  (steps
    (window-size 1000 1600)
    (expect-visible (text "Row 1"))
    (expect-visible (text "Row 50"))
    (scroll 300)
    (scroll 700)
    (scroll 940)
    (expect-visible (text "Row 941"))
    (expect-visible (text "Row 990"))))
