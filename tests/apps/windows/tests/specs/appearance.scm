(test "change the window material, scheme and title bar without moving the status bar"
  (setup (screen-size 960 720) (local-storage "window-start" "appearance"))
  (steps
    (expect-dump (window :width 520 :height 320 :title "Appearance"
                   (vstack :views 1
                     (vstack :views 1
                       (button "Next look")))
                   (status-bar
                     (text "Ready"))))
    (click (button "Next look"))
    (expect-dump (window :width 520 :height 320 :scheme dark :material under-window-background :title-bar transparent :title "Appearance"
                   (vstack :views 1
                     (vstack :views 1
                       (button "Next look")))
                   (status-bar
                     (text "Ready"))))
    (click (button "Next look"))
    (expect-dump (window :width 520 :height 320 :scheme light :material window-background :title-bar over-content :title "Appearance"
                   (vstack :views 1
                     (vstack :views 1
                       (button "Next look")))
                   (status-bar
                     (text "Ready"))))
    (click (button "Next look"))
    (expect-dump (window :width 520 :height 320 :scheme dark :material content-background :title "Appearance"
                   (vstack :views 1
                     (vstack :views 1
                       (button "Next look")))
                   (status-bar
                     (text "Ready"))))
    (click (button "Next look"))
    (expect-dump (window :width 520 :height 320 :scheme light :material under-page-background :title-bar transparent :title "Appearance"
                   (vstack :views 1
                     (vstack :views 1
                       (button "Next look")))
                   (status-bar
                     (text "Ready"))))
    (click (button "Next look"))
    (expect-dump (window :width 520 :height 320 :scheme dark :material sidebar :title-bar over-content :title "Appearance"
                   (vstack :views 1
                     (vstack :views 1
                       (button "Next look")))
                   (status-bar
                     (text "Ready"))))
    (click (button "Next look"))
    (expect-dump (window :width 520 :height 320 :scheme light :material header-view :title "Appearance"
                   (vstack :views 1
                     (vstack :views 1
                       (button "Next look")))
                   (status-bar
                     (text "Ready"))))
    (click (button "Next look"))
    (expect-dump (window :width 520 :height 320 :scheme dark :material titlebar :title-bar transparent :title "Appearance"
                   (vstack :views 1
                     (vstack :views 1
                       (button "Next look")))
                   (status-bar
                     (text "Ready"))))
    (click (button "Next look"))
    (expect-dump (window :width 520 :height 320 :scheme light :material menu :title-bar over-content :title "Appearance"
                   (vstack :views 1
                     (vstack :views 1
                       (button "Next look")))
                   (status-bar
                     (text "Ready"))))
    (click (button "Next look"))
    (expect-dump (window :width 520 :height 320 :scheme dark :material popover :title "Appearance"
                   (vstack :views 1
                     (vstack :views 1
                       (button "Next look")))
                   (status-bar
                     (text "Ready"))))
    (click (button "Next look"))
    (expect-dump (window :width 520 :height 320 :scheme light :material sheet :title-bar transparent :title "Appearance"
                   (vstack :views 1
                     (vstack :views 1
                       (button "Next look")))
                   (status-bar
                     (text "Ready"))))
    (click (button "Next look"))
    (expect-dump (window :width 520 :height 320 :scheme dark :material hud-window :title-bar over-content :title "Appearance"
                   (vstack :views 1
                     (vstack :views 1
                       (button "Next look")))
                   (status-bar
                     (text "Ready"))))
    (click (button "Next look"))
    (expect-dump (window :width 520 :height 320 :scheme light :material full-screen-ui :title "Appearance"
                   (vstack :views 1
                     (vstack :views 1
                       (button "Next look")))
                   (status-bar
                     (text "Ready"))))
    (click (button "Next look"))
    (expect-dump (window :width 520 :height 320 :scheme dark :material tool-tip :title-bar transparent :title "Appearance"
                   (vstack :views 1
                     (vstack :views 1
                       (button "Next look")))
                   (status-bar
                     (text "Ready"))))
    (click (button "Next look"))
    (expect-dump (window :width 520 :height 320 :scheme light :material selection :title-bar over-content :title "Appearance"
                   (vstack :views 1
                     (vstack :views 1
                       (button "Next look")))
                   (status-bar
                     (text "Ready"))))
    (click (button "Next look"))
    (expect-dump (window :width 520 :height 320 :background adaptive:faf3e3:2a2118 :title "Appearance"
                   (vstack :views 1
                     (vstack :views 1
                       (button "Next look")))
                   (status-bar
                     (text "Ready"))))
    (screenshot "solid")
    (click (button "Next look"))
    (expect-dump (window :width 520 :height 320 :title "Appearance"
                   (vstack :views 1
                     (vstack :views 1
                       (button "Next look")))
                   (status-bar
                     (text "Ready"))))
    (expect-visible (within (status-bar) (text "Ready")))))
