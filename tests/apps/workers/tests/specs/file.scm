; A worker builds a report for the dropped file. The page keeps the file as the
; input of a prepared search, which prepares once for successive queries. Closing
; the file lets the input and its lines go.
(test "file"
  (setup
    (worker-pool 1))
  (steps
    (choose "Lab")
    (drop "tests/fixtures/hello.txt")
    (await-work)
    (fill (text-field) "hello")
    (await-work)
    (fill (text-field) "fixture")
    (await-work)
    (expect-workers :limit 1 :live 1 :running 0 :queued 0 :started 1 :answered 3 :lost 0 :stopped 0 :timed-out 0 :dropped 0 :prepared 1)
    (expect-handles :kept 1)
    (expect-dump (window :width 600 :height 416
                   (vstack :views 1
                     (vstack :views 2
                       (hstack :views 3
                         (text "Workers" :text-style title2 :weight semibold)
                         (spacer)
                         (text "Roc jobs off the main thread" :color secondary-label :text-style caption1))
                       (vstack :views 2
                         (hstack :views 3
                           (spacer)
                           (segmented :items ("Mandelbrot" "Lab" "March" "Posts") :selected "Lab")
                           (spacer))
                         (vstack :views 7
                           (hstack :views 2
                             (button "Crash a job")
                             (text "" :text-style callout))
                           (hstack :views 2
                             (button "Run 24 jobs")
                             (text "" :text-style callout))
                           (hstack :views 3
                             (button "Slow job")
                             (button "Cancel" :enabled #f)
                             (text "" :text-style callout))
                           (hstack :views 2
                             (button "Timed job")
                             (text "" :text-style callout))
                           (divider)
                           (drop-zone
                             (hstack :views 4
                               (image doc.text.magnifyingglass)
                               (text "Inspected in a worker." :text-style callout)
                               (spacer)
                               (file-button "Choose…")))
                           (box :border line:1:separator :fill text-background
                             (vstack :views 4
                               (hstack :views 3
                                 (text "hello.txt report.txt" :text-style headline)
                                 (spacer)
                                 (button "Save Report…"))
                               (text "21 bytes, 1 lines, FNV-1a 06ec95d042c623c7; the report is 76 bytes" :color secondary-label :text-style callout)
                               (text "SHA-256 7dd577451abc68bfde0c735f9a184b3ac76bf52f3b4043b371bc54cce6961403" :design monospaced :text-style caption1)
                               (hstack :views 4
                                 (text-field "fixture")
                                 (text "1 line contains “fixture”" :text-style callout)
                                 (spacer)
                                 (button "Close"))))))))))
    (click (button "Close"))
    (await-work)
    (expect-absent (button "Save Report…"))
    (expect-workers :answered 3 :prepared 1)
    (expect-handles :kept 0 :file 0)))
