; The other window has the keys when one hides, and a status item still works when no
; window is on the screen. A hidden window keeps the app open.
(test "hide one of two"
  (setup (local-storage "window-start" "hidden-pair"))
  (steps
    (activate-window (window "Main"))
    (click (within (window "Second") (button "Hide Main")))
    (expect-window (window "Main") hidden)
    (expect-window (window "Second") visible)
    (close-window (window "Second"))
    (expect-window (window "Main") hidden)
    (expect-dump (window :width 320 :height 56 :title "Main" :hidden #t
                   (vstack :views 1
                     (text "Main page"))
                   (status-item "Clock" :icon "symbol:clock" :items ("Show" "Hide" "Details" "Ask Where It Is"))))
    (menu-button (status-item "Clock") "Show")
    (expect-window (window "Main") visible)
    (expect-visible (text "Main page"))))
