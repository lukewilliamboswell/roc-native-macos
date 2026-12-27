; Rows with a least height and lines, which the keyboard selects as others.
(test "lines and a least height of rows"
  (setup (local-storage "gallery-page" "list-lines"))
  (steps
    (expect-tab-order (list "Heights") (outline "Trees"))
    (focus (list "Heights"))
    (press "ArrowDown")
    (press "ArrowDown")
    (expect-selected (within (list "Heights") (list-row "Item 2")) true)
    (press "alt+ArrowRight")
    (press "alt+cmd+ArrowRight")
    (screenshot "list-lines")
    (expect-dump (window :width 360 :height 452
                   (vstack :views 1
                     (vstack :views 2
                       (list :rows 3 :with-views 3 :selected 1 :height 190 :visible-from 0 :visible-to 2 :columns (tree height) :headings ("Tree" "Height") :widths (138 90) :grid "solid solid" :min-row-height 40 :selection-shape pill :tint purple
                         (row
                           (text "Item 1")
                           (text "1 m"))
                         (row :selected #t
                           (text "Item 2")
                           (text "2 m"))
                         (row
                           (text "Item 3")
                           (text "3 m")))
                       (outline :rows 3 :with-views 3 :height 190 :visible-from 0 :visible-to 2 :columns (tree height) :headings ("Tree" "Height") :widths (130 90) :grid "dashed none" :min-row-height 40 :selection-shape pill :tint purple
                         (outline-row :depth 0 :disclosure leaf
                           (text "Oak")
                           (box :fill teal))
                         (outline-row :depth 0 :disclosure leaf
                           (text "Elm")
                           (box :fill teal))
                         (outline-row :depth 0 :disclosure leaf
                           (text "Ash")
                           (box :fill teal)))))))))
