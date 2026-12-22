(test "the cells follow their column keys"
  (setup
    (local-storage "contacts" "Contacts 1\n2\n1\nBEGIN:VCARD\nVERSION:3.0\nFN:Ada A. Liskov\nN:Liskov;Ada A.;;;\nORG:Computing Group\nEMAIL:ada@example.com\nADR:;;;Boston;;;\nEND:VCARD\n"))
  (steps
    (expect-visible (list-row "Ada A. Liskov"))
    (expect-tree (list 1)
      (list :rows 1 :with-views 1 :selected-count 1 :height _ :visible-from 0 :visible-to 0
        :columns (name company city email) :headings ("Name" "Company" "City" "Email") :widths (155 125 95 175)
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
    (expect-tree (list 1)
      (list :rows 1 :with-views 1 :selected-count 1 :height _ :visible-from 0 :visible-to 0
        :columns (email name company city) :headings ("Email" "Name" "Company" "City") :widths (175 155 125 95)
        _))
    (expect-tree (list-row "Ada A. Liskov")
      (row :selected #t
        (text "ada@example.com" :color secondary-label :text-style caption1)
        (text "Ada A. Liskov" :text-style headline)
        (text "Computing Group" :color secondary-label :text-style caption1)
        (text "Boston" :color secondary-label :text-style caption1)))
    (focus (list 1))
    (expect-focused (list 1))
    (press "opt+ArrowRight")
    (press "opt+shift+ArrowRight")
    (expect-visible (list-row "Ada A. Liskov"))
    (expect-tree (list 1)
      (list :rows 1 :with-views 1 :selected-count 1 :height _ :visible-from 0 :visible-to 0
        :columns (name email company city) :headings ("Name" "Email" "Company" "City") :widths (155 175 125 95)
        _))
    (expect-metric-delta turns 0)
    ; Email is highlighted after the move. Sort the Name column now
    ; at its left and check the native arrow without leaving the list.
    (press "opt+ArrowLeft")
    (press "opt+Space")
    (expect-focused (list 1))
    (expect-sort "name" ascending)
    (expect-tree (list 1)
      (list :rows 2 :with-views 2 :selected-count 1 :height _ :visible-from 0 :visible-to 1 :floating "L"
        :columns (name email company city) :headings ("Name" "Email" "Company" "City") :widths (155 175 125 95)
        :sort (name ascending)
        (row :section #t (text "L" :text-style headline))
        (row :selected #t
          (text "Ada A. Liskov" :text-style headline)
          (text "ada@example.com" :color secondary-label :text-style caption1)
          (text "Computing Group" :color secondary-label :text-style caption1)
          (text "Boston" :color secondary-label :text-style caption1))))
    (press "opt+Space")
    ; The rows stay where they are, so the window is not measured again.
    (expect-work (layout-pass = 0) (fitting-size = 0))
    (expect-sort "name" descending)
    (expect-focused (list 1))
    ; Name is still highlighted. Widen it by 16 points.
    (press "opt+cmd+ArrowRight")
    (press "opt+cmd+ArrowRight")
    ; The app opens again with the columns as they were left.
    (reload)
    (expect-visible (list-row "Ada A. Liskov"))
    (expect-tree (list 1)
      (list :rows 1 :with-views 1 :selected-count 1 :height _ :visible-from 0 :visible-to 0
        :columns (name email company city) :headings ("Name" "Email" "Company" "City") :widths (171 175 125 95)
        _))))
