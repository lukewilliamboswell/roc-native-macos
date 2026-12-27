; The message stands over the middle of the list, which keeps its place and its height.
(test "no-match"
  (steps
    (await-work)
    (fill (toolbar-search) "No Such Contact")
    (await-work)
    (expect-dump (window :width 1080 :height 620 :title "Contacts"
                   (vstack :views 0
                     (panes _
                       (content
                         (vstack :views 2
                           (edit-command)
                           (drop-zone :outline while-dragging
                             (split :axis side-by-side :primary 560 :collapsed expanded
                               (overlay :horizontal center :vertical center
                                 (list :rows 0 :with-views 0 :selected-count 0 :height 598
                                   :columns (name company city email) :headings ("Name" "Company" "City" "Email") :widths _ :fill ("Email"))
                                 (vstack :views 3
                                   (image magnifyingglass)
                                   (text "No contacts match “No Such Contact”" :color secondary-label :text-style headline)
                                   (text "Check the spelling or try another search." :color secondary-label :text-style subheadline)))
                               _))))))
                   _
                   _))
    (expect-visible (text "No contacts match “No Such Contact”"))
    (expect-visible (text "0 of 200"))
    (clear (toolbar-search))
    (await-work)
    (expect-absent (text "No contacts match “No Such Contact”"))
    (expect-visible (text "200 of 200"))))
