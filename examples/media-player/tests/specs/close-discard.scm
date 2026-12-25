; The editor can be hidden while the window still has unsaved changes.
(test "close-discard"
  (setup (audio-clock manual))
  (steps
    (await-work)
    (click (button "New"))
    (fill (text-field "Preset name") "Aurora")
    (choose (segmented) "Hide Panels")
    (expect-dump (window :width _ :height _ :title _ :edited #t _))
    (close-window)
    (expect-tree (alert "Save changes to “Aurora”?")
      (alert "Save changes to “Aurora”?" :style warning
        (button "Save" :role normal)
        (button "Don't Save" :role destructive)
        (button "Cancel" :role cancel)))
    (click (within (alert "Save changes to “Aurora”?") (button "Cancel")))
    (expect-absent (alert "Save changes to “Aurora”?"))
    (choose (segmented) "Editor")
    (expect-text (text-field "Preset name") "Aurora")
    (close-window)
    (click (within (alert "Save changes to “Aurora”?") (button "Don't Save")))
    (expect-exit)))
