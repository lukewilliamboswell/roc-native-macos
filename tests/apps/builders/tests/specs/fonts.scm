; A design for all that is in a part of the page. FontTests checks each control.
(test "fonts"
  (setup
    (local-storage "gallery-page" "fonts"))
  (steps
    (expect-dump (window :width 440 :height 200
                   (vstack :views 1
                     (vstack :views 2
                       (checkbox "Serif" :checked #f)
                       (font :design monospaced
                         (vstack :views 3
                           (wrap :lines 1
                             (button "Export" :frame (0 0 69 20))
                             (text "Pages" :frame (77 0 41 16)))
                           (wrap :lines 1
                             (text "Page 11" :design monospaced-digits :frame (0 0 57 16))
                             (text "Usual" :design proportional :frame (65 0 35 16))
                             (font :design rounded :frame (108 0 59 20)
                               (button "Round")))
                           (list :rows 60 :with-views 2 :height 80 :visible-from 0 :visible-to 1
                             (row :views 1
                               (text "Row 0" :text-style title1))
                             (row :views 1
                               (text "Row 1" :text-style title1))
                             (row)
                             (more))))))))
    (toggle (checkbox "Serif"))
    (expect-dump (window :width 440 :height 200
                   (vstack :views 1
                     (vstack :views 2
                       (checkbox "Serif" :checked #t)
                       (font :design serif
                         (vstack :views 3
                           (wrap :lines 1
                             (button "Export" :frame (0 0 62 20))
                             (text "Pages" :frame (70 0 36 16)))
                           (wrap :lines 1
                             (text "Page 11" :design monospaced-digits :frame (0 0 48 16))
                             (text "Usual" :design proportional :frame (56 0 35 16))
                             (font :design rounded :frame (99 0 59 20)
                               (button "Round")))
                           (list :rows 60 :with-views 2 :height 80 :visible-from 0 :visible-to 1
                             (row :views 1
                               (text "Row 0" :text-style title1))
                             (row :views 1
                               (text "Row 1" :text-style title1))
                             (row)
                             (more))))))))))
