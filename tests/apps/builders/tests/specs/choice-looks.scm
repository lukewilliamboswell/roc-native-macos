; A dropdown and tokens have the same content in every look.
(test "looks of dropdowns and tokens"
  (setup (env "MACOS_GALLERY_PAGE" "choice-looks"))
  (steps
    (expect-tree (dropdown "Push") (dropdown "Apple" :items ("Apple" "Pear")))
    (expect-tree (dropdown "Toolbar") (dropdown "Apple" :items ("Apple" "Pear") :bezel toolbar))
    (expect-tree (dropdown "Borderless purple") (dropdown "Apple" :items ("Apple" "Pear") :bezel borderless :tint purple))
    (expect-accessible (dropdown "Borderless purple") :role pop-up-button :label "Borderless purple" :value "Apple")
    (choose (dropdown "Borderless purple") "Pear")
    (expect-text (dropdown "Badge") "Pear")
    (expect-disabled (dropdown "Badge off") true)
    (expect-tree (token-field "Plain tokens") (token-field "Plain tokens" :tokens ("Ash" "Elm tree") :style plain-squared))
    (expect-tokens (token-field "Plain tokens") "Ash" "Elm tree")
    (screenshot "choice-looks")))
