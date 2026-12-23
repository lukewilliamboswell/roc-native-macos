; Search narrows the table and opening a match shows the full card.
(test "search-select"
  (steps
    (await-work)
    (expect-accessible (search-field) :label "Search contacts")
    (expect-accessible (list "Contacts") :role table :label "Contacts")
    (fill (search-field "Search contacts") "Lisbon")
    (await-work)
    (expect-visible (text "12 of 200"))
    (expect-visible (text "Meera Anand"))
    (scroll 1)
    (await-work)
    (select (list-row "Alma Ruiz"))
    (await-work)
    (expect-visible (text "alma.ruiz@example.com" 2))
    (expect-visible (text "Send the updated workshop schedule on Friday."))
    (expect-work (view-create <= 40))
    (expect-accessible (image "Email") :role image :label "Email")
    (expect-accessible (image "City") :role image :label "City")
    (screenshot "readme")
    (expect-selected (list-row "Alma Ruiz") true)
    (expect-selected (list-row 12) true)
    ; The last Lisbon result is at the viewport boundary. Record the
    ; whole tree after narrowing the same selection to a single match.
    (clear (search-field "Search contacts"))
    (await-work)
    (expect-visible (text "200 of 200"))
    (fill (search-field "Search contacts") "ALMA RUIZ")
    (await-work)
    (expect-visible (text "1 of 200"))
    (expect-selected (list-row "Alma Ruiz") true)
    (expect-accessibility (window "Contacts" :enabled #f
                            (scroll-area :enabled #f
                              (static-text :value "Contacts")
                              (text-field "Search contacts" :value "ALMA RUIZ" :focused #t)
                              (button "New Contact")
                              (static-text :value "1 of 200")
                              (scroll-area :enabled #f
                                (table "Contacts" :rows 1
                                  (group :enabled #f
                                    (button "Name")
                                    (button "Company")
                                    (button "City")
                                    (button "Email"))
                                  (unknown :enabled #f
                                    (static-text :value "Alma Ruiz")
                                    (static-text :value "Juniper Press")
                                    (static-text :value "Lisbon")
                                    (static-text :value "alma.ruiz@example.com")))
                                (scroll-bar :value 0
                                  (value-indicator :value 0 :enabled #f)
                                  (button :enabled #f)
                                  (button :enabled #f)
                                  (button :enabled #f)
                                  (button :enabled #f)))
                              (static-text :value "Alma Ruiz")
                              (static-text :value "Family")
                              (static-text :value "Climbing")
                              (static-text :value "Work")
                              (static-text :value "Workshop planning")
                              (static-text :value "Lisbon")
                              (static-text :value "Photography")
                              (image "Company")
                              (static-text :value "Juniper Press")
                              (image "Email")
                              (static-text :value "alma.ruiz@example.com")
                              (image "Phone")
                              (static-text :value "+1-415-555-0100")
                              (image "City")
                              (static-text :value "Lisbon")
                              (image "Note")
                              (static-text :value "Send the updated workshop schedule on Friday.")
                              (button "Edit")
                              (button "Delete")
                              (static-text :value "Drop a vCard here")
                              (button "Import…")
                              (button "Export vCard…")
                              (button "Export CSV…"))))
    (expect-dump (window :width 1060 :height 559 :title "Contacts"
                   (vstack :views 1
                     (vstack :views 4
                       (hstack :views 4
                         (text "Contacts" :text-style title2 :weight semibold)
                         (search-field "ALMA RUIZ")
                         (button "New Contact")
                         (shortcut))
                       (hstack :views 2
                         (vstack :views 2
                           (text "1 of 200" :color secondary-label :design monospaced-digits :text-style caption1)
                           (list :rows 1 :with-views 1 :selected-count 1 :height 405 :visible-from 0 :visible-to 0 :columns (name company city email) :headings ("Name" "Company" "City" "Email") :widths (155 125 95 175)
                             (row :selected #t
                               (text "Alma Ruiz" :text-style headline)
                               (text "Juniper Press" :color secondary-label :text-style caption1)
                               (text "Lisbon" :color secondary-label :text-style caption1)
                               (text "alma.ruiz@example.com" :color secondary-label :text-style caption1))))
                         (box :border line:1:separator :fill text-background
                           (vstack :views 10
                             (hstack :views 2
                               (image person.crop.circle.fill)
                               (text "Alma Ruiz" :text-style title1 :weight semibold))
                             (wrap :lines 2
                               (box :frame _
                                 (text "Family" :text-style caption1 :weight medium))
                               (box :frame _
                                 (text "Climbing" :text-style caption1 :weight medium))
                               (box :frame _
                                 (text "Work" :text-style caption1 :weight medium))
                               (box :frame _
                                 (text "Workshop planning" :text-style caption1 :weight medium))
                               (box :frame _
                                 (text "Lisbon" :text-style caption1 :weight medium))
                               (box :frame _
                                 (text "Photography" :text-style caption1 :weight medium)))
                             (divider)
                             (hstack :views 2
                               (image building.2 :label Company)
                               (text "Juniper Press"))
                             (hstack :views 2
                               (image envelope :label Email)
                               (text "alma.ruiz@example.com"))
                             (hstack :views 2
                               (image phone :label Phone)
                               (text "+1-415-555-0100"))
                             (hstack :views 2
                               (image mappin.and.ellipse :label City)
                               (text "Lisbon"))
                             (hstack :views 2
                               (image note.text :label Note)
                               (text "Send the updated workshop schedule on Friday."))
                             (spacer)
                             (hstack :views 2
                               (button "Edit")
                               (button "Delete")))))
                       (hstack :views 5
                         (drop-zone
                           (text "Drop a vCard here" :color secondary-label :text-style caption1))
                         (file-button "Import…")
                         (spacer)
                         (button "Export vCard…")
                         (button "Export CSV…"))
                       (shortcut)))))))
