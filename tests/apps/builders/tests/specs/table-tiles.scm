(test "a window of tiles follows the viewport"
  (setup (env "MACOS_GALLERY_PAGE" "table-tiles"))
  (steps
    (expect-accessible (tiles "Samples") :label "Samples")
    (window-size 400 320)
    (expect-dump (window :width 400 :height 280
                   (vstack :views 1
                     (tiles :tiles 401 :with-views 9 :per-line 3 :height 240 :visible-from 0 :visible-to 8
                       (tile
                         (text "Long section"))
                       (tile
                         (text "Item 1"))
                       (tile
                         (text "Item 2"))
                       (more)))))
    (select (tile 2))
    (expect-selected (tile "Item 1") true)
    (window-size 760 320)
    (expect-dump (window :width 760 :height 280
                   (vstack :views 1
                     (tiles :tiles 401 :with-views 18 :per-line 6 :selected 1 :height 240 :visible-from 0 :visible-to 17
                       (tile
                         (text "Long section"))
                       (tile :selected #t
                         (text "Item 1"))
                       (tile
                         (text "Item 2"))
                       (more)))))
    (expect-selected (within (tiles "Samples") (tile 2)) true)
    (scroll (tiles 1) 400)
    (expect-visible (tile 401))
    (expect-absent (tile 2))
    (scroll (tiles 1) 0)
    (expect-selected (tile 2) true)
    (select (tile 401))
    (expect-selected (tile 401) true)
    (expect-selected (tile "Item 400") true)))
