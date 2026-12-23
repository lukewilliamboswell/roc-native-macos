; The stored page comes after someone has typed at launch, so it stays away.
(test "typed at launch"
  (setup (local-storage "recent" "tools/editor") (hold-worker-replies))
  (steps
    (fill (combo-box "Repository") "tools/editor")
    (click (button "Load"))
    (stub-http "page" :status 200 :body "[{\"id\":2,\"tag_name\":\"v2\",\"name\":\"\"}]")
    (run-effect 1)
    (await-work)
    (expect-visible (button "v2"))
    (reload)
    (fill (combo-box "Repository") "someone/app")
    (await-work)
    (expect-text (combo-box "Repository") "someone/app")
    (expect-absent (button "v2"))
    (expect-visible (text "Enter an owner and repository, then press Return."))))
