; Save on an invalid draft releases the held quit and keeps the bad text.
(test "quit-invalid"
  (setup (audio-clock manual))
  (steps
    (await-work)
    (select (list-row "Scope"))
    (choose (segmented) "Editor")
    (fill (text-area) "{\"version\": 2}")
    (quit)
    (click (within (alert "Save changes to “Scope”?") (button "Save")))
    (expect-absent (alert "Save changes to “Scope”?"))
    (expect-visible (text "version is 2; this app reads version 1"))
    (expect-text (text-area) "{\"version\": 2}")
    (quit)
    (click (within (alert "Save changes to “Scope”?") (button "Don't Save")))
    (expect-exit)))
