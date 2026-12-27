; Code stays as a person typed it, whatever their settings are. So does a text for which the app asks it.
(test "text that macOS does not change"
  (setup (env "MACOS_GALLERY_PAGE" "kept-text"))
  (steps
    (expect-tree (text-area "Letter") (text-area "Apple"))
    (expect-tree (text-area "Source") (text-area "Apple" :substitutions off))
    (expect-tree (search-field "Query") (search-field "Apple" :substitutions off))
    (expect-tree (combo-box "Branch") (combo-box "Apple" :substitutions off))
    (expect-tree (token-field "Labels") (token-field "Labels" :tokens ("one") :substitutions off))
    (expect-tree (editable-text "Apple") (editable-text "Apple" :substitutions off))
    (fill (text-area "Source") "")
    (type (text-area "Source") "{\"a\": 'b'} -- ")
    (expect-text (text-area "Source") "{\"a\": 'b'} -- ")
    (fill (text-field "Command") "")
    (type (text-field "Command") "say \"a\" -- ")
    (expect-text (text-field "Command") "say \"a\" -- ")
    (expect-tree (text-field "Command") (text-field "say \"a\" -- " :substitutions off))))
