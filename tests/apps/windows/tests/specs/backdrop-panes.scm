(test "a backdrop is behind the content beside the panes"
  (setup (local-storage "window-start" "backdrop-panes"))
  (steps
    (expect-dump (window :width 732 :height 320 :background adaptive:faf3e3:2a2118 :title-bar transparent :title "Backdrop"
                   (vstack :views 0
                     (panes
                       (sidebar
                         (text "Chapters"))
                       (content
                         (scroll :views 1 :height 295 :axis vertical :content-width 320 :content-height 804 :visible (0 0 320 295)
                           (vstack :views 2
                             (button "Open")
                             (vstack :views 31
                               (text "A line of the page")
                               (text "A line of the page")
                               (text "A line of the page")
                               (text "A line of the page")
                               (text "A line of the page")
                               (text "A line of the page")
                               (text "A line of the page")
                               (text "A line of the page")
                               (text "A line of the page")
                               (text "A line of the page")
                               (text "A line of the page")
                               (text "A line of the page")
                               (text "A line of the page")
                               (text "A line of the page")
                               (text "A line of the page")
                               (text "A line of the page")
                               (text "A line of the page")
                               (text "A line of the page")
                               (text "A line of the page")
                               (text "A line of the page")
                               (text "A line of the page")
                               (text "A line of the page")
                               (text "A line of the page")
                               (text "A line of the page")
                               (text "A line of the page")
                               (text "A line of the page")
                               (text "A line of the page")
                               (text "A line of the page")
                               (text "A line of the page")
                               (text "A line of the page")
                               (text "The end")))))
                       (inspector
                         (text "About"))))
                   (toolbar :style automatic
                     (flexible-space)
                     (item "Share"))
                   (backdrop
                     (box :fill "gradient:to-bottom-trailing:orange,clear,purple"))
                   (status-bar
                     (text "No result"))))
    (screenshot "start")
    (scroll-to (text "The end"))
    (screenshot "scrolled")
    (scroll-to (button "Open"))
    (window-size 900 480)
    (screenshot "wide")
    (screenshot "behind" :inactive)
    (click (button "Open"))
    (expect-visible (text "In front of the backdrop"))
    (screenshot "sheet")
    (click (button "Done"))
    (click (toolbar-item "Share"))
    (expect-visible (text "Shared"))))
