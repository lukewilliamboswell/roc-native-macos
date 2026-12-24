; Load a project and read a different release using only the keyboard.
(test "keyboard"
  (steps
    (expect-tab-order (combo-box "Repository") (secure-field "GitHub token") (button "Load"))
    (expect-accessibility (window "releases" :enabled #f
                            (scroll-area :enabled #f
                              (static-text :value "Releases")
                              (static-text :value "GitHub")
                              (static-text :value "Repository")
                              (combo-box "Repository" :value "roc-lang/roc" :focused #t)
                              (text-field "GitHub token")
                              (button "Load")
                              (static-text :value "Enter an owner and repository, then press Return.")
                              (scroll-area :enabled #f
                                (static-text :value "Releases will appear here."))
                              (scroll-area :enabled #f
                                (static-text :value "Choose a release to read its notes and see the available files.")))))
    (focus (combo-box "Repository"))
    (fill (combo-box "Repository") "tools/editor")
    (press "Enter")
    (expect-request 1 :method "GET" :url "https://api.github.com/repos/tools/editor/releases" :timeout 10000)
    (stub-http "page" :status 200 :body "[{\"id\":1,\"tag_name\":\"v2\",\"body\":\"New notes.\"},{\"id\":2,\"tag_name\":\"v1\",\"body\":\"Original notes.\"}]")
    (run-effect 1)
    (await-work)
    (expect-visible (text "tools/editor  ·  2 releases"))
    (expect-visible (text "New notes."))
    (expect-tab-order (combo-box "Repository") (secure-field "GitHub token") (button "Load") (button "v2") (button "v1"))
    (focus (button "v1"))
    (press " " :heard false)
    (expect-visible (text "Original notes."))
    (expect-accessibility (window "releases" :enabled #f
                            (scroll-area :enabled #f
                              (static-text :value "Releases")
                              (static-text :value "GitHub")
                              (static-text :value "Repository")
                              (combo-box "Repository" :value "tools/editor")
                              (text-field "GitHub token")
                              (button "Load")
                              (static-text :value "tools/editor  ·  2 releases")
                              (scroll-area :enabled #f
                                (button "v2")
                                (static-text :value "Undated")
                                (static-text :value "")
                                (button "v1" :focused #t)
                                (static-text :value "Undated")
                                (static-text :value "Selected"))
                              (scroll-area :enabled #f
                                (static-text :value "v1")
                                (static-text :value "Stable")
                                (static-text :value "Undated")
                                (static-text :value "v1")
                                (static-text :value "")
                                (button "View on GitHub" :enabled #f)
                                (static-text :value "Release notes")
                                (static-text :value "Original notes.")
                                (static-text :value "Files (0)")
                                (static-text :value "No files attached.")))))))
