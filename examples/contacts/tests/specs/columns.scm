(test "the cells follow their column keys"
  (setup
    (database "book" "tests/fixtures/one.db"))
  (steps
    (await-work)
    (expect-visible (list-row "Ada A. Liskov"))
    (expect-tree (list "Contacts")
      (list :rows 1 :with-views 1 :selected-count 1 :height _ :visible-from 0 :visible-to 0
        :columns (name company city email) :headings ("Name" "Company" "City" "Email") :widths (155 125 95 175) :fill ("Email")
        _))
    (expect-tree (list-row "Ada A. Liskov")
      (row :selected #t
        (text "Ada A. Liskov" :text-style headline)
        (text "Computing Group" :color secondary-label :text-style caption1)
        (text "Boston" :color secondary-label :text-style caption1)
        (text "ada@example.com" :color secondary-label :text-style caption1)))
    (mark-metrics)
    (move-column "email" 0)
    (expect-metric-delta turns 0)
    (expect-visible (list-row "Ada A. Liskov"))
    (expect-tree (list "Contacts")
      (list :rows 1 :with-views 1 :selected-count 1 :height _ :visible-from 0 :visible-to 0
        :columns (email name company city) :headings ("Email" "Name" "Company" "City") :widths (175 155 125 95) :fill ("Email")
        _))
    (expect-tree (list-row "Ada A. Liskov")
      (row :selected #t
        (text "ada@example.com" :color secondary-label :text-style caption1)
        (text "Ada A. Liskov" :text-style headline)
        (text "Computing Group" :color secondary-label :text-style caption1)
        (text "Boston" :color secondary-label :text-style caption1)))
    (focus (list "Contacts"))
    (expect-focused (list "Contacts"))
    (press "opt+ArrowRight")
    (press "opt+shift+ArrowRight")
    (expect-visible (list-row "Ada A. Liskov"))
    (expect-tree (list "Contacts")
      (list :rows 1 :with-views 1 :selected-count 1 :height _ :visible-from 0 :visible-to 0
        :columns (name email company city) :headings ("Name" "Email" "Company" "City") :widths (155 175 125 95) :fill ("Email")
        _))
    (expect-metric-delta turns 0)
    ; Email is highlighted after the move. Sort the Name column now
    ; at its left and check the native arrow without leaving the list.
    (press "opt+ArrowLeft")
    (press "opt+Space")
    (await-work)
    (expect-focused (list "Contacts"))
    (expect-sort "name" ascending)
    (expect-tree (list "Contacts")
      (list :rows 2 :with-views 2 :selected-count 1 :height _ :visible-from 0 :visible-to 1 :floating "L"
        :columns (name email company city) :headings ("Name" "Email" "Company" "City") :widths (155 175 125 95) :fill ("Email")
        :sort (name ascending)
        (row :section #t (text "L" :text-style headline))
        (row :selected #t
          (text "Ada A. Liskov" :text-style headline)
          (text "ada@example.com" :color secondary-label :text-style caption1)
          (text "Computing Group" :color secondary-label :text-style caption1)
          (text "Boston" :color secondary-label :text-style caption1))))
    (press "opt+Space")
    (await-work)
    ; The rows stay where they are, so the window is not measured again.
    (expect-work (layout-pass = 0) (fitting-size = 0))
    (expect-sort "name" descending)
    (expect-focused (list "Contacts"))
    ; Name is still highlighted. Widen it by 16 points.
    (press "opt+cmd+ArrowRight")
    (press "opt+cmd+ArrowRight")
    ; The app opens again with the columns as they were left.
    (reload)
    (await-work)
    (expect-visible (list-row "Ada A. Liskov"))
    (expect-tree (list "Contacts")
      (list :rows 1 :with-views 1 :selected-count 1 :height _ :visible-from 0 :visible-to 0
        :columns (name email company city) :headings ("Name" "Email" "Company" "City") :widths (171 175 125 95) :fill ("Email")
        _))))
