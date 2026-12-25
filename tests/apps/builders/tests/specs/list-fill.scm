; Columns that fill share the room that the others leave, in a table and in an outline.
; One that a person makes wider keeps its width, also in the next launch, and the other
; takes the rest.
(test "columns that take the room that is left"
  (setup (local-storage "gallery-page" "list-fill"))
  (steps
    (window-size 700 420)
    (screenshot "list-fill-wide")
    (window-size 420 420)
    (screenshot "list-fill-narrow")
    (focus (list "Trees"))
    (press "alt+ArrowRight")
    (press "alt+cmd+ArrowRight")
    (press "alt+cmd+ArrowRight")
    (window-size 700 420)
    (reload)
    (expect-dump (window :width 700 :height 420
                   (vstack :views 1
                     (vstack :views 2
                       (list :rows 2 :with-views 2 :height 140 :visible-from 0 :visible-to 1 :columns (tree height note) :headings ("Tree" "Height" "Note") :widths (136 60 372) :fill ("Note")
                         (row
                           (text "First sample")
                           (text "1 m")
                           (text "Seen beside the path to the lake"))
                         (row
                           (text "Second sample")
                           (text "2 m")
                           (text "Seen beside the path to the lake")))
                       (outline :rows 2 :with-views 2 :height 140 :visible-from 0 :visible-to 1 :columns (wood age) :headings ("Wood" "Age") :widths (525 80) :fill ("Wood")
                         (outline-row :depth 0 :disclosure leaf
                           (text "The wood behind the old mill, where the oaks are")
                           (text "90"))
                         (outline-row :depth 0 :disclosure leaf
                           (text "Elms")
                           (text "90")))))))))
