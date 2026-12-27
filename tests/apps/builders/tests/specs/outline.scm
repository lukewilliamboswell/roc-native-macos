(test "outline disclosure and selection follow the app"
  (setup (local-storage "gallery-page" "outline"))
  (steps
    (expect-accessible (outline) :role outline :label "Files")
    (expect-tab-order (outline 1))
    (focus (outline "Files"))
    (expect-focused (outline))
    (expect-expanded (within (outline "Files") (outline-row "Project")) false)
    (expect-expanded (within (outline "Files") (outline-row "Empty")) true)
    (expect-absent (within (outline "Files") (outline-row "Notes")))
    (expect-visible (text "Selects 0, deselects 0"))
    (expand (within (outline "Files") (outline-row "Restricted")))
    (expect-visible (text "Restricted refused"))
    (expect-expanded (within (outline "Files") (outline-row "Restricted")) false)
    (expand (within (outline "Files") (outline-row "Project")))
    (expect-visible (text "Project expanded"))
    (expect-expanded (within (outline "Files") (outline-row "Project")) true)
    (expect-visible (within (outline "Files") (outline-row "Read me")))
    (select (within (outline "Files") (outline-row "Read me")))
    (expect-selected (within (outline "Files") (outline-row "Read me")) true)
    (expect-visible (text "Selects 1, deselects 0"))
    (expect-dump (window :width 360 :height 248
                   (vstack :views 1
                     (vstack :views 4
                       (outline :rows 5 :with-views 5 :selected 2 :height 160 :visible-from 0 :visible-to 4
                         (outline-row :depth 0 :disclosure expanded
                           (text "Project"))
                         (outline-row :depth 1 :disclosure expanded
                           (text "Notes"))
                         (outline-row :depth 2 :disclosure leaf :selected #t
                           (text "Read me"))
                         (more))
                       (text "Project expanded")
                       (text "Selects 1, deselects 0")
                       (edit-command)))))
    (collapse (within (outline "Files") (outline-row "Project")))
    (expect-visible (text "Project collapsed"))
    (expect-expanded (within (outline "Files") (outline-row "Project")) false)
    (expect-selected (within (outline "Files") (outline-row "Project")) false)
    (expect-absent (within (outline "Files") (outline-row "Notes")))
    (expect-absent (within (outline "Files") (outline-row "Read me")))
    (expect-visible (text "Selects 1, deselects 0"))
    (expect-dump (window :width 360 :height 248
                   (vstack :views 1
                     (vstack :views 4
                       (outline :rows 3 :with-views 3 :height 160 :visible-from 0 :visible-to 2
                         (outline-row :depth 0 :disclosure collapsed
                           (text "Project"))
                         (outline-row :depth 0 :disclosure collapsed
                           (text "Restricted"))
                         (outline-row :depth 0 :disclosure expanded
                           (text "Empty")))
                       (text "Project collapsed")
                       (text "Selects 1, deselects 0")
                       (edit-command)))))
    (expand (within (outline "Files") (outline-row "Project")))
    (expect-selected (within (outline "Files") (outline-row "Read me")) false)
    (select (within (outline "Files") (outline-row "Read me")))
    (press "Backspace" :heard true)
    (expect-visible (text "Delete Read me"))
    (deselect)
    (expect-selected (within (outline "Files") (outline-row "Read me")) false)
    (expect-visible (text "Selects 2, deselects 1"))))
