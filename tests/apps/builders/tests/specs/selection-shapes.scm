; The shape behind a selected row and a selected tile, with the keyboard and without it.
(test "shapes of the selection"
  (setup (local-storage "gallery-page" "selection-shapes"))
  (steps
    (expect-selected (within (tiles "Pill tiles") (tile "Elm")) true)
    (focus (tiles "Pill tiles"))
    (screenshot "selection-shapes-pill")
    (focus (tiles "Rounded tiles"))
    (screenshot "selection-shapes-rounded")
    (focus (list "Rounded rows"))
    (screenshot "selection-shapes-rows")
    (expect-dump (window :width 688 :height 312
                   (vstack :views 1
                     (hstack :views 4
                       (vstack :views 2
                         (list :rows 3 :with-views 3 :selected 1 :height 110 :visible-from 0 :visible-to 2 :min-row-height 28 :tint purple
                           (row :views 1
                             (text "Oak"))
                           (row :views 1 :selected #t
                             (text "Elm"))
                           (row :views 1
                             (text "Ash")))
                         (tiles :tiles 3 :with-views 3 :per-line 1 :selected 1 :height 130 :visible-from 0 :visible-to 2 :tint purple
                           (tile
                             (text "Oak"))
                           (tile :selected #t
                             (text "Elm"))
                           (tile
                             (text "Ash"))))
                       (vstack :views 2
                         (list :rows 3 :with-views 3 :selected 1 :height 110 :visible-from 0 :visible-to 2 :min-row-height 28 :selection-shape square :tint purple
                           (row :views 1
                             (text "Oak"))
                           (row :views 1 :selected #t
                             (text "Elm"))
                           (row :views 1
                             (text "Ash")))
                         (tiles :tiles 3 :with-views 3 :per-line 1 :selected 1 :height 130 :visible-from 0 :visible-to 2 :selection-shape square :tint purple
                           (tile
                             (text "Oak"))
                           (tile :selected #t
                             (text "Elm"))
                           (tile
                             (text "Ash"))))
                       (vstack :views 2
                         (list :rows 3 :with-views 3 :selected 1 :height 110 :visible-from 0 :visible-to 2 :min-row-height 28 :selection-shape pill :tint purple
                           (row :views 1
                             (text "Oak"))
                           (row :views 1 :selected #t
                             (text "Elm"))
                           (row :views 1
                             (text "Ash")))
                         (tiles :tiles 3 :with-views 3 :per-line 1 :selected 1 :height 130 :visible-from 0 :visible-to 2 :selection-shape pill :tint purple
                           (tile
                             (text "Oak"))
                           (tile :selected #t
                             (text "Elm"))
                           (tile
                             (text "Ash"))))
                       (vstack :views 2
                         (list :rows 3 :with-views 3 :selected 1 :height 110 :visible-from 0 :visible-to 2 :min-row-height 28 :selection-shape rounded:5 :tint purple
                           (row :views 1
                             (text "Oak"))
                           (row :views 1 :selected #t
                             (text "Elm"))
                           (row :views 1
                             (text "Ash")))
                         (tiles :tiles 3 :with-views 3 :per-line 1 :selected 1 :height 130 :visible-from 0 :visible-to 2 :selection-shape rounded:5 :tint purple
                           (tile
                             (text "Oak"))
                           (tile :selected #t
                             (text "Elm"))
                           (tile
                             (text "Ash"))))))))))
