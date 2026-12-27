; A 200 answer shows its status, its size and the start of its body. The file of
; the body is closed when a worker has read it.
(test "answer"
  (setup
    (env "HTTP_FETCH_URL" "https://example.com/"))
  (steps
    (click (button "Fetch"))
    (expect-request 1 :method "GET" :url "https://example.com/")
    (stub-http "hello" :url "https://example.com/" :status 200 :body "Hello, world." :headers (("content-type" "text/plain")))
    (run-effect 1)
    (expect-visible (text "#1: 13 B from https://example.com/"))
    (await-work)
    (expect-handles :file 0)
    (expect-visible (text "200"))
    (expect-visible (text "Hello, world."))
    (expect-disabled (button "Cancel") true)
    (screenshot "readme")
    (expect-dump (window :width 560 :height 278
                   (vstack :views 1
                     (vstack :views 5
                       (text "HTTP fetch" :text-style title2 :weight semibold)
                       (box
                         (vstack :views 2
                           (form :views 1
                             (hstack :views 4
                               (image globe)
                               (text-field "https://example.com/")
                               (button "Fetch")
                               (button "Cancel" :enabled #f)))
                           (hstack :views 2
                             (checkbox "Time out after 2 s" :checked #f)
                             (file-button "Send File…"))))
                       (text "Response" :text-style headline)
                       (hstack :views 3
                         (box :fill green
                           (text "200" :color adaptive:ffffff:ffffff :text-style caption1 :weight bold))
                         (spinner "Request" idle)
                         (text "#1: 13 B from https://example.com/" :color secondary-label))
                       (box :border line:1:separator :fill text-background
                         (text "Hello, world." :design monospaced :text-style callout))))))))
