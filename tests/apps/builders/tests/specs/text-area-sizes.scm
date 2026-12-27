; The text of an area has the size of that in a field.
(test "text areas in four sizes"
  (setup (local-storage "gallery-page" "text-area-sizes"))
  (steps
    (fill (text-area "Small notes") "Elms have oval leaves.")
    (expect-text (text-area "Regular notes") "Elms have oval leaves.")
    (expect-accessible (text-area "Small notes") :role text-area :label "Small notes" :value "Elms have oval leaves.")
    (screenshot "text-area-sizes")
    (expect-dump (window :width 432 :height 312
                   (vstack :views 1
                     (vstack :views 4
                       (hstack :views 2
                         (text-field "Elms have oval leaves.")
                         (text-area "Elms have oval leaves." :size mini))
                       (hstack :views 2
                         (text-field "Elms have oval leaves.")
                         (text-area "Elms have oval leaves." :size small))
                       (hstack :views 2
                         (text-field "Elms have oval leaves.")
                         (text-area "Elms have oval leaves."))
                       (hstack :views 2
                         (text-field "Elms have oval leaves.")
                         (text-area "Elms have oval leaves." :size large))))))))
