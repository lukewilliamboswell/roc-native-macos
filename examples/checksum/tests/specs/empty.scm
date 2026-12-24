; The first screen offers a picker as well as a drop target.
(test "empty"
  (steps
    (expect-text (spinner "Computing digests") "idle")
    (expect-visible (text "Checksum"))
    (expect-visible (text "Choose a file to see its SHA-256 digest."))
    (expect-visible (text "0 of 0 match"))
    (expect-accessible (file-button "Choose Files…") :role button :label "Choose Files…")
    (expect-tab-order (file-button "Check Signature…") (file-button "Choose Files…") (text-field "Expected SHA-256") (button "Clear"))
    (expect-accessibility (window "checksum" :enabled #f
                            (scroll-area :enabled #f
                              (static-text :value "Checksum")
                              (button "Check Signature…")
                              (button "Choose Files…")
                              (static-text :value "Drop downloads and a SHA256SUMS file here")
                              (static-text :value "Or paste the publisher’s SHA-256 below to check a single download.")
                              (static-text :value "Expected")
                              (text-field "Expected SHA-256" :value "" :focused #t)
                              (scroll-area :enabled #f
                                (static-text :value "Choose a file to see its SHA-256 digest."))
                              (static-text :value "0 of 0 match")
                              (static-text :value "")
                              (button "Clear")
                              (button "Save Report…" :enabled #f)
                              (static-text :value ""))))
    (expect-dump (window :width 700 :height 567
                   (vstack :views 1
                     (form :views 8
                       (hstack :views 5
                         (image checkmark.seal.fill)
                         (text "Checksum" :text-style title1 :weight semibold)
                         (spacer)
                         (file-button "Check Signature…")
                         (file-button "Choose Files…"))
                       (drop-zone
                         (vstack :views 2
                           (text "Drop downloads and a SHA256SUMS file here" :text-style headline)
                           (text "Or paste the publisher’s SHA-256 below to check a single download." :color secondary-label :text-style caption1)))
                       (paste-files)
                       (hstack :views 2
                         (text "Expected" :weight medium)
                         (text-field ""))
                       (box :border line:1:separator :fill text-background
                         (scroll :views 1 :height 270 :axis vertical :content-width 604 :content-height 44 :visible (0 0 604 270)
                           (text "Choose a file to see its SHA-256 digest." :color secondary-label)))
                       (hstack :views 6
                         (text "0 of 0 match" :design monospaced-digits :weight semibold)
                         (spinner "Computing digests" idle)
                         (status-text "")
                         (spacer)
                         (button "Clear")
                         (button "Save Report…" :enabled #f))
                       (status-text "" :text-style caption1)
                       (shortcut)))))))
