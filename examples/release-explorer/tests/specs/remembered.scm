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
    ; The next launch opens with the page that loaded last.
    (reload)
    (await-work)
    (expect-visible (text "Prerelease"))
    (expect-visible (text "someone/app  ·  1 release when last loaded"))
    (choose (combo-box) "someone/app")
    (expect-text (combo-box) "someone/app")))
