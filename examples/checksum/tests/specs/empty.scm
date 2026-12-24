; The first screen offers a picker as well as a drop target.
(test "empty"
  (steps
    (expect-text (spinner "Computing digests") "idle")
    (expect-visible (text "Checksum"))
    (expect-visible (text "No files to show. Choose files or a folder to see their SHA-256 digests."))
    (expect-visible (text "No files"))
    (expect-accessible (file-button "Choose Files…") :role button :label "Choose Files…")
    (expect-tab-order (file-button "Check Signature…") (button "Choose Folder…") (file-button "Choose Files…") (text-field "Expected SHA-256") (checkbox "Only problems") (button "Clear"))
    (expect-accessibility (window "checksum" :enabled #f
                            (scroll-area :enabled #f
                              (static-text :value "Checksum")
                              (button "Check Signature…")
                              (button "Choose Folder…")
                              (button "Choose Files…")
                              (static-text :value "Drop downloads, a folder or a SHA256SUMS file here")
                              (static-text :value "Or paste the publisher’s SHA-256 below to check a single download.")
                              (static-text :value "Expected")
                              (text-field "Expected SHA-256" :value "" :focused #t)
                              (check-box "Only problems" :value 0)
                              (scroll-area :enabled #f
                                (static-text :value "No files to show. Choose files or a folder to see their SHA-256 digests."))
                              (static-text :value "No files")
                              (static-text :value "")
                              (button "Clear")
                              (button "Save Report…" :enabled #f)
                              (static-text :value ""))))
    (expect-dump (window :width 700 :height 595
                   (vstack :views 1
                     (form :views 9
                       (hstack :views 6
                         (image checkmark.seal.fill)
                         (text "Checksum" :text-style title1 :weight semibold)
                         (spacer)
                         (file-button "Check Signature…")
                         (button "Choose Folder…")
                         (file-button "Choose Files…"))
                       (drop-zone
                         (vstack :views 2
                           (text "Drop downloads, a folder or a SHA256SUMS file here" :text-style headline)
                           (text "Or paste the publisher’s SHA-256 below to check a single download." :color secondary-label :text-style caption1)))
                       (paste-files)
                       (hstack :views 2
                         (text "Expected" :weight medium)
                         (text-field ""))
                       (checkbox "Only problems" :checked #f)
                       (box :border line:1:separator :fill text-background
                         (scroll :views 1 :height 270 :axis vertical :content-width 604 :content-height 44 :visible (0 0 604 270)
                           (text "No files to show. Choose files or a folder to see their SHA-256 digests." :color secondary-label)))
                       (hstack :views 6
                         (text "No files" :design monospaced-digits :weight semibold)
                         (spinner "Computing digests" idle)
                         (status-text "")
                         (spacer)
                         (button "Clear")
                         (button "Save Report…" :enabled #f))
                       (status-text "" :text-style caption1)
                       (shortcut)))))))
