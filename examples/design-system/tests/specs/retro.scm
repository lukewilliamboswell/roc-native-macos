; A theme whose buttons have a surface of their own. They are still pushed, and the main one with Return.
(test "retro"
  (setup (local-storage "theme" "Retro"))
  (steps
    (press "cmd+2" :heard true)
    (click (button "Duplicate"))
    (expect-visible (text "Last action: Duplicate"))
    (screenshot "buttons")
    (press "cmd+3" :heard true)
    (toggle (checkbox "Samples enabled"))
    (press "cmd+2" :heard true)
    (expect-disabled (button "Duplicate") true)))
