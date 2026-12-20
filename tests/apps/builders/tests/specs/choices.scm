(test "display labels and stored keys"
  (steps
    (choose (segmented) "Locators")
    (toggle (disclosure "Details"))
    (expect-tree (dropdown 3) (dropdown "Juice" :items ("Tea" "Tea" "Juice")))
    (expect-visible (text "Key third"))
    (choose (dropdown 3) "Tea")
    (expect-text (dropdown 3) "Tea")
    (expect-visible (text "Key first"))
    (choose (dropdown 3) "Juice")
    (expect-visible (text "Key third"))))
