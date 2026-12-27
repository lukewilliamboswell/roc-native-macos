; Without AppKit's frame the lists, the tiles and the text area fill their boxes, and
; the keyboard goes round them as before.
(test "lists, tiles and a text area without a frame"
  (setup (local-storage "gallery-page" "frameless"))
  (steps
    (expect-tab-order (list "Trees") (outline "Woods") (tiles "Leaves") (text-area "Note"))
    (expect-accessible (list "Trees") :role table :label "Trees")
    (expect-accessible (outline "Woods") :role outline :label "Woods")
    (focus (list "Trees"))
    (press "ArrowDown")
    (expect-selected (within (list "Trees") (list-row "Elm")) true)
    (screenshot "frameless-list")
    (press "alt+ArrowRight")
    (press "alt+cmd+ArrowRight")
    (expect-focused (list "Trees"))
    (press "Tab")
    (expect-focused (outline "Woods"))
    (press "ArrowUp")
    (expect-selected (within (outline "Woods") (outline-row "Oak")) true)
    (press "Tab")
    (press "ArrowRight")
    (expect-selected (within (tiles "Leaves") (tile "Elm")) true)
    (screenshot "frameless-tiles")
    (fill (text-area "Note") "Elms have oval leaves.")
    (expect-text (text-area "Note") "Elms have oval leaves.")
    (screenshot "frameless")
    (expect-dump (window :width 600 :height 376
                   (vstack :views 1
                     (grid :columns 2
                       (box :border line:1:separator :fill adaptive:dcebfa:1d3a57 :frame (12 12 262 150)
                         (list :rows 3 :with-views 3 :selected 1 :height 150 :visible-from 0 :visible-to 2 :columns (tree leaves) :headings ("Tree" "Leaves") :widths (128 100) :background adaptive:dcebfa:1d3a57 :border none
                           (row
                             (text "Oak")
                             (text "Lobed" :color accent))
                           (row :selected #t
                             (text "Elm")
                             (text "Oval" :color accent))
                           (row
                             (text "Ash")
                             (text "Feathered" :color accent))))
                       (box :border line:1:separator :fill adaptive:dcebfa:1d3a57 :frame (286 12 262 150)
                         (outline :rows 3 :with-views 3 :selected 2 :height 150 :visible-from 0 :visible-to 2 :background clear :border none
                           (outline-row :depth 0 :disclosure expanded
                             (text "North wood"))
                           (outline-row :depth 1 :disclosure leaf
                             (text "Oak"))
                           (outline-row :depth 1 :disclosure leaf :selected #t
                             (text "Elm"))))
                       (box :border line:1:separator :fill adaptive:dcebfa:1d3a57 :frame (12 174 262 150)
                         (tiles :tiles 3 :with-views 3 :per-line 3 :selected 1 :height 150 :visible-from 0 :visible-to 2 :background clear :border none :tint purple
                           (tile
                             (text "Oak"))
                           (tile :selected #t
                             (text "Elm"))
                           (tile
                             (text "Ash"))))
                       (box :border line:1:separator :fill adaptive:dcebfa:1d3a57 :frame (286 174 262 150)
                         (text-area "Elms have oval leaves." :background clear :border none :color brown))))))))
