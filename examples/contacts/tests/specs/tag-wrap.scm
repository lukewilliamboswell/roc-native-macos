; The selected contact keeps its categories while the card reflows.
(test "tag-wrap"
  (steps
    (await-work)
    (window-size 1405 630)
    (fill (toolbar-search) "Alma Ruiz")
    (await-work)
    (select (list-row "Alma Ruiz"))
    (await-work)
    (expect-visible (text "Family"))
    (expect-visible (text "Climbing"))
    (expect-visible (text "Work"))
    (expect-accessible (text "Family") :role static-text :value "Family")
    (expect-tree (split 1)
      (split :axis side-by-side :primary 560 :collapsed expanded _
        (box :border line:1:separator :fill text-background
          (vstack :views 10 _ (wrap :lines 1 _ _ _ _ _ _) _ _ _ _ _ _ _ _))))
    (window-size 1080 630)
    (expect-tree (split 1)
      (split :axis side-by-side :primary 560 :collapsed expanded _
        (box :border line:1:separator :fill text-background
          (vstack :views 10 _ (wrap :lines 2 _ _ _ _ _ _) _ _ _ _ _ _ _ _))))
    (expect-visible (text "Photography"))
    (click (button "Edit"))
    (fill (text-field "Company") "Juniper Books")
    (click (button "Save"))
    (await-work)
    (expect-visible (text "Juniper Books" 2))
    (expect-visible (text "Climbing"))
    (fill (toolbar-search) "Manon Laurent")
    (await-work)
    (select (list-row "Manon Laurent"))
    (await-work)
    (expect-visible (text "manon.laurent@example.com" 2))
    (expect-visible (text "Design"))
    (expect-absent (text "Family"))))
