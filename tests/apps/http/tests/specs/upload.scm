; A chosen file is the body of a PUT request. The page shows how much of it was sent, and
; the answer has a body like any other.
(test "upload"
  (setup
    (env "HTTP_FETCH_URL" "https://example.com/reports"))
  (steps
    (files (file-button "Send File…") "tests/fixtures/lines.txt")
    (expect-request 1 :method "PUT" :url "https://example.com/reports" :file "lines.txt" :size 15)
    (http-progress 1 upload 6 15)
    (expect-visible (text "Fetching #1: 6 B of 15 B"))
    (stub-http "taken" :status 201 :body "Stored.")
    (run-effect 1)
    (await-work)
    (expect-visible (text "201"))
    (expect-visible (text "Stored."))
    (expect-metric-delta effects_progress 1)))
