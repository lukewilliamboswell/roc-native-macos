(test "remembered"
  (setup (local-storage "recent" "corrupt\ntools/editor\nTools/Editor"))
  (steps
    (choose (combo-box) "tools/editor")
    (expect-text (combo-box) "tools/editor")
    (fill (combo-box "Repository") "someone/app")
    (click (button "Load"))
    (stub-http "page" :status 200 :body "[{\"id\":2,\"tag_name\":\"preview\",\"name\":\"\",\"prerelease\":true}]")
    (run-effect 1)
    (await-work)
    (expect-visible (text "Prerelease"))
    (reload)
    (choose (combo-box) "someone/app")
    (expect-text (combo-box) "someone/app")))
