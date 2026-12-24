; Only the shown category is on the page. Going round leaves nothing behind.
(test "switching"
  (steps
    (press "cmd+1" :heard true) (press "cmd+2" :heard true) (press "cmd+3" :heard true) (press "cmd+4" :heard true)
    (press "cmd+5" :heard true) (press "cmd+6" :heard true) (press "cmd+7" :heard true) (press "cmd+8" :heard true)
    (expect-absent (button "Export"))
    (mark-metrics)
    (press "cmd+1" :heard true) (press "cmd+2" :heard true) (press "cmd+3" :heard true) (press "cmd+4" :heard true)
    (press "cmd+5" :heard true) (press "cmd+6" :heard true) (press "cmd+7" :heard true) (press "cmd+8" :heard true)
    (expect-no-new-live-allocations)))
