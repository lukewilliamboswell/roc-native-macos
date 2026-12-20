; Invalid submissions do not consume a request number.
(test "bad-name"
  (steps
    (fill (combo-box "Repository") "not/a/repository")
    (click (button "Load"))
    (expect-announcement 1 "Enter a repository as owner/name, for example roc-lang/roc." :politeness polite)
    (expect-announcements 1)
    (expect-visible (text "Enter a repository as owner/name, for example roc-lang/roc."))
    (expect-pending-effects 0)
    (fill (combo-box "Repository") "a/b?")
    (click (button "Load"))
    (expect-pending-effects 0)
    (fill (combo-box "Repository") "roc-lang/roc")
    (click (button "Load"))
    (expect-request 1 :method "GET" :url "https://api.github.com/repos/roc-lang/roc/releases" :timeout 10000)))
