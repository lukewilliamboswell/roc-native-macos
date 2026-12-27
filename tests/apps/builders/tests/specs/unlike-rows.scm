; The list mounts a row as it scrolls into sight. Rows of the two kinds leave and
; come at the same time, and each shows its own props.
(test "a row that scrolls into sight shows its own props"
  (setup
    (local-storage "gallery-page" "unlike-rows"))
  (steps
    (expect-tree (text "Row 1") (text "Row 1"))
    (expect-tree (text "Row 2") (text "Row 2" :font-size 24))
    (scroll 151)
    (expect-tree (text "Row 151") (text "Row 151"))
    (expect-tree (text "Row 152") (text "Row 152" :font-size 24))
    (scroll 100)
    (expect-tree (text "Row 101") (text "Row 101"))
    (expect-tree (text "Row 102") (text "Row 102" :font-size 24))
    (scroll 0)
    (expect-tree (text "Row 1") (text "Row 1"))
    (expect-tree (text "Row 2") (text "Row 2" :font-size 24))))
