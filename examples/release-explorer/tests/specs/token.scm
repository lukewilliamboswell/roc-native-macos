(test "token"
  (setup (env "RELEASE_EXPLORER_GITHUB_TOKEN" "demo-only"))
  (steps
    (expect-tree (secure-field "GitHub token") (secure-field "GitHub token" :filled #t))
    (click (button "Load"))
    (stub-http "page" :status 403 :body "{}" :headers (("x-ratelimit-remaining" "0")))
    (run-effect 1)
    (await-work)
    (expect-announcement 1 "GitHub’s request limit was reached. Try again soon." :politeness polite)
    (expect-announcements 1)
    (expect-visible (text "GitHub’s request limit was reached. Try again soon."))
    (fill (secure-field "GitHub token") "")
    (expect-tree (secure-field "GitHub token") (secure-field "GitHub token" :filled #f))))
