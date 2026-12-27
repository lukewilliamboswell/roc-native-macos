; A field takes input in the same way with every look.
(test "looks of fields"
  (setup (env "MACOS_GALLERY_PAGE" "field-looks"))
  (steps
    (expect-tree (text-field "Bezel text") (text-field "Apple"))
    (expect-tree (text-field "Bare text") (text-field "Apple" :border none))
    (expect-tree (text-field "Own text") (text-field "Apple" :background adaptive:d6e6ff:1a3359 :border none :color adaptive:1a3359:ffe8b0))
    (expect-accessible (text-field "Own text") :role text-field :label "Own text" :value "Apple")
    (screenshot "field-looks")
    (fill (text-field "Own text") "Quince")
    (expect-text (text-field "Bare text") "Quince")
    (type (search-field "Own search") "s")
    (choose (combo-box "Own combo") "Pear")
    (expect-text (search-field "Bezel search") "Pear")
    (set-date (date-picker "Own day") (date 2027 6 21))
    (expect-date (date-picker "Own day off") (date 2027 6 21))
    (expect-disabled (date-picker "Own day off") true)))
