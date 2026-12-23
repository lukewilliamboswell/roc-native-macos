; The selected contact keeps its categories while the card reflows.
(test "tag-wrap"
  (steps
    (await-work)
    (window-size 1405 630)
    (fill (search-field) "Alma Ruiz")
    (await-work)
    (select (list-row "Alma Ruiz"))
    (await-work)
    (expect-visible (text "Family"))
    (expect-visible (text "Climbing"))
    (expect-visible (text "Work"))
    (expect-accessible (text "Family") :role static-text :value "Family")
    (expect-dump (window :width _ :height _ :title "Contacts"
      (vstack :views 1
        (vstack :views 4 _
          (hstack :views 2 _
            (box :border line:1:separator :fill text-background
              (vstack :views 10 _ (wrap :lines 1 _ _ _ _ _ _) _ _ _ _ _ _ _ _)))
          _ _))))
    (window-size 1115 630)
    (expect-dump (window :width _ :height _ :title "Contacts"
      (vstack :views 1
        (vstack :views 4 _
          (hstack :views 2 _
            (box :border line:1:separator :fill text-background
              (vstack :views 10 _ (wrap :lines 2 _ _ _ _ _ _) _ _ _ _ _ _ _ _)))
          _ _))))
    (window-size 1405 630)
    (expect-visible (text "Photography"))
    (click (button "Edit"))
    (fill (text-field "Company") "Juniper Books")
    (click (button "Save"))
    (await-work)
    (expect-visible (text "Juniper Books" 2))
    (expect-visible (text "Climbing"))
    (fill (search-field) "Manon Laurent")
    (await-work)
    (select (list-row "Manon Laurent"))
    (await-work)
    (expect-visible (text "manon.laurent@example.com" 2))
    (expect-visible (text "Design"))
    (expect-absent (text "Family"))))
