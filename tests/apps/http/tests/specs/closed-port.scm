; A stubbed connection refusal shows why there is no answer.
(test "closed-port"
  (steps
    (fill (text-field) "http://127.0.0.1:9/")
    (click (button "Fetch"))
    (expect-pending-effects 1)
    (expect-request 1 :method "GET" :url "http://127.0.0.1:9/" :timeout 0)
    (expect-disabled (button "Cancel") false)
    (fail-http "refused" :kind unreachable)
    (run-effect 1)
    (expect-pending-effects 0)
    (expect-visible (text "FAILED"))
    (expect-dump (window :width 560 :height 278
                   (vstack :views 1
                     (vstack :views 5
                       (text "HTTP fetch" :text-style title2 :weight semibold)
                       (box
                         (vstack :views 2
                           (form :views 1
                             (hstack :views 4
                               (image globe)
                               (text-field "http://127.0.0.1:9/")
                               (button "Fetch")
                               (button "Cancel" :enabled #f)))
                           (hstack :views 2
                             (checkbox "Time out after 2 s" :checked #f)
                             (file-button "Send File…"))))
                       (text "Response" :text-style headline)
                       (hstack :views 3
                         (box :fill orange
                           (text "FAILED" :color adaptive:ffffff:ffffff :text-style caption1 :weight bold))
                         (spinner "Request" idle)
                         (text "#1: Unreachable" :color secondary-label))
                       (box :border line:1:separator :fill text-background
                         (text "The start of the body appears here." :color tertiary-label :design monospaced :text-style callout))))))))
