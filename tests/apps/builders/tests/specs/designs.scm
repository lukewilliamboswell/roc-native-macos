; The designs of the system font, the colours and weights of a symbol, and a drop
; zone without an outline. LookTests checks what AppKit draws for them.
(test "designs"
  (setup
    (local-storage "gallery-page" "designs"))
  (steps
    (expect-dump (window :width 436 :height 365
                   (vstack :views 1
                     (vstack :views 10
                       (checkbox "Strong" :checked #f)
                       (hstack :views 4
                         (text "Proportional" :design proportional :text-style title2 :weight semibold)
                         (text "Rounded" :design rounded :text-style title2 :weight semibold)
                         (text "Serif" :design serif :text-style title2 :weight semibold)
                         (text "Monospaced" :design monospaced :text-style title2 :weight semibold))
                       (hstack :views 4
                         (text "Proportional 1:11" :design proportional-monospaced-digits)
                         (text "Rounded 1:11" :design rounded-monospaced-digits)
                         (text "Serif 1:11" :design serif-monospaced-digits)
                         (text "Monospaced 1:11" :design monospaced))
                       (text "Follows the switch")
                       (status-text "Saved 11 times" :design rounded-monospaced-digits)
                       (editable-text "Serif name")
                       (text-area "")
                       (surface "" :width 120 :height 40 :pacing on-demand
                         (space :points)
                         (text "11:11" label 24.0 60.0,20.0 :design rounded-monospaced-digits))
                       (hstack :views 7
                         (image person.crop.circle.badge.plus)
                         (image person.crop.circle.badge.plus :color hierarchical:accent)
                         (image person.crop.circle.badge.plus :color "palette:green secondary-label")
                         (image cloud.sun.rain.fill :color "palette:gray yellow blue")
                         (image exclamationmark.triangle.fill :label Warning :color multicolor)
                         (image star :weight heavy)
                         (image star.square.fill :label "Follows the switch"))
                       (drop-zone :outline while-dragging
                         (text "No files yet"))))))
    (expect-accessibility (window "builders" :enabled #f
                            (scroll-area :enabled #f
                              (check-box "Strong" :value 0)
                              (static-text :value "Proportional")
                              (static-text :value "Rounded")
                              (static-text :value "Serif")
                              (static-text :value "Monospaced")
                              (static-text :value "Proportional 1:11")
                              (static-text :value "Rounded 1:11")
                              (static-text :value "Serif 1:11")
                              (static-text :value "Monospaced 1:11")
                              (static-text :value "Follows the switch")
                              (static-text :value "Saved 11 times")
                              (text-field :value "Serif name")
                              (scroll-area :enabled #f
                                (text-area "Rounded notes" :value "" :enabled #f :focused #t)
                                (scroll-bar :value 0 :enabled #f))
                              (image "Warning")
                              (image "Follows the switch")
                              (static-text :value "No files yet"))))
    (toggle (checkbox "Strong"))
    (expect-tree (text "Follows the switch") (text "Follows the switch" :design rounded-monospaced-digits))
    (expect-tree (image "Follows the switch") (image star.square.fill :label "Follows the switch" :color hierarchical:red :weight bold))
    (toggle (checkbox "Strong"))
    (expect-tree (text "Follows the switch") (text "Follows the switch"))
    (expect-tree (image "Follows the switch") (image star.square.fill :label "Follows the switch"))
    (drop (drop-zone) "tests/fixtures/message.txt")
    (expect-visible (text "Quiet drop zone"))))
