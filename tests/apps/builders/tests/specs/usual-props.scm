; A builder doesn't send a prop that is the usual one, and the host then draws
; the same as when it is sent.
(test "a usual prop looks the same sent and left out"
  (setup
    (local-storage "gallery-page" "usual-props"))
  (steps
    (expect-dump (window :width 360 :height 473
                   (vstack :views 1
                     (vstack :views 3
                       (checkbox "Send every prop" :checked #f)
                       (text "Large when sent")
                       (group-box "Samples"
                         (vstack :views 12
                           (text "Plain text")
                           (hstack :views 3
                             (image star.fill)
                             (asset-image mark.png :pixels 1024x1024 :width 40 :height 40)
                             (box
                               (text "In a box")))
                           (button "Press")
                           (link "Follow")
                           (checkbox "Check" :checked #f)
                           (switch "Switch" :checked #f)
                           (text-field "")
                           (search-field "")
                           (dropdown "One" :items ("One" "Two"))
                           (slider :value 3.0)
                           (stepper "Stepper" :value 3 :min 0 :max 10)
                           (date-picker "Date" :date 2028-02-29)))))))
    (toggle (checkbox "Send every prop"))
    (expect-dump (window :width 360 :height 485
                   (vstack :views 1
                     (vstack :views 3
                       (checkbox "Send every prop" :checked #t)
                       (text "Large when sent" :font-size 24)
                       (group-box "Samples"
                         (vstack :views 12
                           (text "Plain text")
                           (hstack :views 3
                             (image star.fill)
                             (asset-image mark.png :pixels 1024x1024 :width 40 :height 40)
                             (box
                               (text "In a box")))
                           (button "Press")
                           (link "Follow")
                           (checkbox "Check" :checked #f)
                           (switch "Switch" :checked #f)
                           (text-field "")
                           (search-field "")
                           (dropdown "One" :items ("One" "Two"))
                           (slider :value 3.0)
                           (stepper "Stepper" :value 3 :min 0 :max 10)
                           (date-picker "Date" :date 2028-02-29)))))))
    (toggle (checkbox "Send every prop"))
    (expect-dump (window :width 360 :height 473
                   (vstack :views 1
                     (vstack :views 3
                       (checkbox "Send every prop" :checked #f)
                       (text "Large when sent")
                       (group-box "Samples"
                         (vstack :views 12
                           (text "Plain text")
                           (hstack :views 3
                             (image star.fill)
                             (asset-image mark.png :pixels 1024x1024 :width 40 :height 40)
                             (box
                               (text "In a box")))
                           (button "Press")
                           (link "Follow")
                           (checkbox "Check" :checked #f)
                           (switch "Switch" :checked #f)
                           (text-field "")
                           (search-field "")
                           (dropdown "One" :items ("One" "Two"))
                           (slider :value 3.0)
                           (stepper "Stepper" :value 3 :min 0 :max 10)
                           (date-picker "Date" :date 2028-02-29)))))))))
