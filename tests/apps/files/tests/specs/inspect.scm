; Inspect shows the file's size, type, SHA-256, preview and file URL. The file
; of 21 bytes is read once for the digest. The job reads it for its start, then
; whole, then in chunks, and once more for its own digest.
(test "inspect"
  (steps
    (files (file-button "Choose Files…") "tests/fixtures/hello.txt")
    (click (button "Inspect"))
    (await-work)
    (expect-work (file-open = 0) (file-read = 5) (file-read-bytes = 105) (main-wake = 4))
    (expect-dump (window :width _ :height _
                   (vstack :views 1
                     (vstack :views 11
                       (hstack :views 6
                         (text "File inspector" :text-style title2 :weight semibold)
                         (spacer)
                         (file-button "Choose Files…")
                         (button "Keep Open")
                         (button "Second Zone")
                         (button "Clear"))
                       (paste-files)
                       (paste-text)
                       (shortcut)
                       (drop-zone
                         (vstack :views 3
                           (image arrow.down.doc)
                           (text "Drop files here" :color secondary-label :text-style headline)
                           (text "Choose a file to see its digest, preview, and URL." :color tertiary-label :text-style caption1)))
                       (text "1 file" :color secondary-label :text-style caption1)
                       (hstack :views 5
                         (button "Copy HTML")
                         (button "Copy picture")
                         (button "Copy files")
                         (button "Copy a built file")
                         (text "Nothing copied" :color secondary-label :text-style caption1))
                       (hstack :views 8
                         (button "Open page")
                         (button "Write mail")
                         (button "Open settings")
                         (button "Open bad URL")
                         (button "Open file")
                         (button "Show in Finder")
                         (button "Open a built file")
                         (text "Nothing opened" :color secondary-label :text-style caption1))
                       (hstack :views 3
                         (drag-source)
                         (text "Answer: Give" :color secondary-label :text-style caption1)
                         (text "Nothing dropped" :color secondary-label :text-style caption1))
                       (box :border line:1:separator
                         (vstack :views 1
                           (hstack :views 6
                             (image doc)
                             (vstack :views 2
                               (text "hello.txt")
                               (text "21 bytes · text/plain" :color secondary-label :text-style caption1))
                             (spacer)
                             (button "First chunk")
                             (button "Other chunks")
                             (button "Inspect"))))
                       (box :border line:1:separator :fill text-background
                         (vstack :views 8
                           (hstack :views 4
                             (image doc.text.magnifyingglass)
                             (text "hello.txt" :text-style headline)
                             (spacer)
                             (button "Save Copy…"))
                           (divider)
                           (hstack :views 2
                             (text "SHA-256" :color secondary-label :text-style caption1)
                             (text "86501f780e3b0baedf53a16cae80a0defcffb5ce1bb167c09ebf9c4f2e669c87" :design monospaced :text-style callout))
                           (hstack :views 2
                             (text "Starts" :color secondary-label :text-style caption1)
                             (text "hello from a fixture" :design monospaced :text-style callout))
                           (hstack :views 2
                             (text "Whole" :color secondary-label :text-style caption1)
                             (text "21 bytes of text" :design monospaced :text-style callout))
                           (hstack :views 2
                             (text "Chunks" :color secondary-label :text-style caption1)
                             (text "1 with 21 bytes, complete" :design monospaced :text-style callout))
                           (hstack :views 2
                             (text "In a job" :color secondary-label :text-style caption1)
                             (text "86501f780e3b0baedf53a16cae80a0defcffb5ce1bb167c09ebf9c4f2e669c87" :design monospaced :text-style callout))
                           (hstack :views 2
                             (text "URL" :color secondary-label :text-style caption1)
                             (text "file://<app>/tests/fixtures/hello.txt" :design monospaced :text-style callout))))))))))
