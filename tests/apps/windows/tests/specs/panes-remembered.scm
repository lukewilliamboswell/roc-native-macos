(test "a sidebar that was hidden stays hidden when the app is opened again"
  (setup
    (local-storage "window-start" "panes")
    (local-storage "__roc_sidebar__:library" "collapsed 250"))
  (steps
    (expect-absent (button "Archive"))
    (press "ctrl+cmd+s")
    (expect-visible (button "Archive"))
    (press "ctrl+cmd+s")
    (reload)
    (expect-absent (button "Archive"))
    (press "ctrl+cmd+s")
    (expect-visible (button "Archive"))))
