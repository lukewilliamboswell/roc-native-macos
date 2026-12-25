; Only the shown category is on the page. Going round to the same one leaves nothing behind.
(test "switching"
  (steps
    (press "cmd+4" :heard true)
    (expect-visible (text-field "Project name"))
    (mark-metrics)
    (press "cmd+5" :heard true)
    (expect-absent (text-field "Project name"))
    (press "cmd+6" :heard true) (press "cmd+7" :heard true) (press "cmd+8" :heard true) (press "cmd+1" :heard true)
    (press "cmd+2" :heard true) (press "cmd+3" :heard true) (press "cmd+4" :heard true)
    (expect-visible (text-field "Project name"))
    (expect-no-new-live-allocations)))
