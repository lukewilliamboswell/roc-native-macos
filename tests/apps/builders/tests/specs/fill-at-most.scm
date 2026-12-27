; A box takes the room up to its limit, and its stack places it in the rest. The window
; can still be made larger than the limits.
(test "boxes that fill up to a limit"
  (setup (local-storage "gallery-page" "fill-at-most"))
  (steps
    (window-size 700 520)
    (screenshot "fill-at-most-wide")
    (expect-dump (window :width 700 :height 520
                   (vstack :views 1
                     (vstack :views 6
                       (vstack :views 1
                         (box :fill accent))
                       (vstack :views 1
                         (box :fill accent))
                       (vstack :views 1
                         (box :fill accent))
                       (hstack :views 3
                         (box :fill green)
                         (box :fill accent)
                         (box :fill green))
                       (vstack :views 1
                         (scroll :views 1 :height 60 :axis vertical :content-width 400 :content-height 20 :visible (0 0 400 60)
                           (vstack :views 1
                             (box :fill accent))))
                       (hstack :views 2
                         (box :fill purple)
                         (box :fill purple))))))
    (window-size 320 380)
    (screenshot "fill-at-most-narrow")
    (expect-dump (window :width 320 :height 380
                   (vstack :views 1
                     (vstack :views 6
                       (vstack :views 1
                         (box :fill accent))
                       (vstack :views 1
                         (box :fill accent))
                       (vstack :views 1
                         (box :fill accent))
                       (hstack :views 3
                         (box :fill green)
                         (box :fill accent)
                         (box :fill green))
                       (vstack :views 1
                         (scroll :views 1 :height 60 :axis vertical :content-width 256 :content-height 20 :visible (0 0 256 60)
                           (vstack :views 1
                             (box :fill accent))))
                       (hstack :views 2
                         (box :fill purple)
                         (box :fill purple))))))))
