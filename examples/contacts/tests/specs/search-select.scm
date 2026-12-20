; Search narrows the table and opening a match shows the full card.
(test "search-select"
  (steps
    (expect-accessible (search-field) :label "Search contacts")
    (fill (search-field "Search contacts") "Lisbon")
    (expect-visible (text "12 of 200"))
    (scroll 1)
    (select (list-row "Alma Ruiz"))
    (expect-visible (text "alma.ruiz@example.com" 2))
    (expect-visible (text "Send the updated workshop schedule on Friday."))
    (expect-work (view-create <= 40))
    (expect-accessible (image "Email") :role image :label "Email")
    (expect-accessible (image "City") :role image :label "City")
    (screenshot "readme")
    (expect-dump (window :width 1060 :height 559
                   (vstack :views 1
                     (vstack :views 4
                       (hstack :views 4
                         (text "Contacts" :text-style title2 :weight semibold)
                         (search-field "Lisbon")
                         (button "New Contact")
                         (shortcut))
                       (hstack :views 2
                         (vstack :views 2
                           (text "12 of 200" :color secondary-label :design monospaced-digits :text-style caption1)
                           (list :rows 12 :with-views 12 :selected 11 :height 405 :visible-from 1 :visible-to 11 :columns (name company city email) :headings ("Name" "Company" "City" "Email")
                             (row
                               (text "Meera Anand" :text-style headline)
                               (text "Northstar Design" :color secondary-label :text-style caption1)
                               (text "Lisbon" :color secondary-label :text-style caption1)
                               (text "meera.anand@example.com" :color secondary-label :text-style caption1))
                             (row
                               (text "Neel Bose" :text-style headline)
                               (text "Orchard Ceramics" :color secondary-label :text-style caption1)
                               (text "Lisbon" :color secondary-label :text-style caption1)
                               (text "neel.bose@example.com" :color secondary-label :text-style caption1))
                             (row
                               (text "Élodie Fleury" :text-style headline)
                               (text "Plover Systems" :color secondary-label :text-style caption1)
                               (text "Lisbon" :color secondary-label :text-style caption1)
                               (text "élodie.fleury@example.com" :color secondary-label :text-style caption1))
                             (more)))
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
                       (shortcut)))))

    (clear (search-field "Search contacts"))
    (expect-visible (text "200 of 200"))
    (fill (search-field "Search contacts") "ALMA RUIZ")
    (expect-visible (text "1 of 200"))))
