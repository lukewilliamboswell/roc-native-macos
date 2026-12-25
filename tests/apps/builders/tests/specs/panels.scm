; A box gets and loses a gradient, a shadow, a line and an opacity. One that can't be
; seen still works, and VoiceOver reads the content of each and nothing of its look.
(test "panels"
  (setup
    (local-storage "gallery-page" "panels"))
  (steps
    (expect-dump (window :width 360 :height 684
                   (vstack :views 1
                     (vstack :views 11
                       (checkbox "Styled" :checked #f)
                       (box
                         (text "Changing"))
                       (box :border line:1:separator :fill material:popover :shadow "drop:8 0 2 0.25:adaptive:000000:000000"
                         (text "Material"))
                       (box :fill material-behind-window:sidebar
                         (text "Sidebar material"))
                       (box :border dashed:2:label :fill "gradient:to-bottom:red,yellow,green"
                         (text "Three colours"))
                       (box :border "sides:1 0 1 0:separator" :fill clear
                         (text "Ruled"))
                       (box :border "sides:2 2 2 2:blue,green,red,orange"
                         (text "Raised"))
                       (box :opacity 0
                         (button "Unseen"))
                       (button "Faced")
                       (menu-button "Faced menu" :items ("Press"))
                       (text "Pressed 0")))))
    (expect-accessibility (window "builders" :enabled #f :focused #t
                            (scroll-area :enabled #f
                              (check-box "Styled" :value 0)
                              (static-text :value "Changing")
                              (static-text :value "Material")
                              (static-text :value "Sidebar material")
                              (static-text :value "Three colours")
                              (static-text :value "Ruled")
                              (static-text :value "Raised")
                              (button "Unseen")
                              (button "Faced")
                              (menu-button "Faced menu")
                              (static-text :value "Pressed 0"))))
    (screenshot "plain")
    (toggle (checkbox "Styled"))
    (expect-dump (window :width 360 :height 684
                   (vstack :views 1
                     (vstack :views 11
                       (checkbox "Styled" :checked #t)
                       (box :border "sides:0 4 0 0:orange" :fill "gradient:to-trailing:blue,purple" :opacity 0.8 :shadow "drop:12 0 4 0.25:adaptive:000000:000000"
                         (text "Changing"))
                       (box :border line:1:separator :fill material:popover :shadow "drop:8 0 2 0.25:adaptive:000000:000000"
                         (text "Material"))
                       (box :fill material-behind-window:sidebar
                         (text "Sidebar material"))
                       (box :border dashed:2:label :fill "gradient:to-bottom:red,yellow,green"
                         (text "Three colours"))
                       (box :border "sides:1 0 1 0:separator" :fill clear
                         (text "Ruled"))
                       (box :border "sides:2 2 2 2:blue,green,red,orange"
                         (text "Raised"))
                       (box :opacity 0
                         (button "Unseen"))
                       (button "Faced")
                       (menu-button "Faced menu" :items ("Press"))
                       (text "Pressed 0")))))
    (expect-accessibility (window "builders" :enabled #f :focused #t
                            (scroll-area :enabled #f
                              (check-box "Styled" :value 1)
                              (static-text :value "Changing")
                              (static-text :value "Material")
                              (static-text :value "Sidebar material")
                              (static-text :value "Three colours")
                              (static-text :value "Ruled")
                              (static-text :value "Raised")
                              (button "Unseen")
                              (button "Faced")
                              (menu-button "Faced menu")
                              (static-text :value "Pressed 0"))))
    (screenshot "styled")
    (click (button "Unseen"))
    (expect-visible (text "Pressed 1"))
    (toggle (checkbox "Styled"))
    (expect-dump (window :width 360 :height 684
                   (vstack :views 1
                     (vstack :views 11
                       (checkbox "Styled" :checked #f)
                       (box
                         (text "Changing"))
                       (box :border line:1:separator :fill material:popover :shadow "drop:8 0 2 0.25:adaptive:000000:000000"
                         (text "Material"))
                       (box :fill material-behind-window:sidebar
                         (text "Sidebar material"))
                       (box :border dashed:2:label :fill "gradient:to-bottom:red,yellow,green"
                         (text "Three colours"))
                       (box :border "sides:1 0 1 0:separator" :fill clear
                         (text "Ruled"))
                       (box :border "sides:2 2 2 2:blue,green,red,orange"
                         (text "Raised"))
                       (box :opacity 0
                         (button "Unseen"))
                       (button "Faced")
                       (menu-button "Faced menu" :items ("Press"))
                       (text "Pressed 1")))))
    ; The button and the menu with a surface of the app work as those of AppKit do.
    (click (button "Faced"))
    (focus (button "Faced"))
    (press " ")
    (expect-visible (text "Pressed 3"))
    (menu-button (menu-button "Faced menu") "Press")
    (expect-visible (text "Pressed 4"))
    (screenshot "faced")))
