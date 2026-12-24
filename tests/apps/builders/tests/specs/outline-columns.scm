(test "tree table displays both columns of a nested row"
  (setup (local-storage "gallery-page" "outline-columns"))
  (steps
    (expect-accessible (outline "File details") :role outline :label "File details")
    (expect-tab-order (outline "File details"))
    (focus (outline 1))
    (expect-focused (outline "File details"))
    (expand (within (outline "File details") (outline-row 1)))
    (expect-expanded (within (outline "File details") (outline-row 1)) true)
    (expect-visible (within (outline "File details") (text "Text document")))
    (expect-dump (window :width 360 :height 248
                   (vstack :views 1
                     (vstack :views 4
                       (outline :rows 5 :with-views 5 :height 160 :visible-from 0 :visible-to 4 :columns (name kind) :headings ("Name" "Kind") :widths _
                         (outline-row :depth 0 :disclosure expanded
                           (text "Project")
                           (text "Folder"))
                         (outline-row :depth 1 :disclosure expanded
                           (text "Notes")
                           (text "Folder"))
                         (outline-row :depth 2 :disclosure leaf
                           (text "Read me")
                           (text "Text document"))
                         (more))
                       (text "Project expanded")
                       (text "Selects 0, deselects 0")
                       (edit-command)))))
    (collapse (within (outline "File details") (outline-row "Project")))
    (expect-expanded (within (outline "File details") (outline-row "Project")) false)
    (expect-absent (within (outline "File details") (text "Text document")))))
