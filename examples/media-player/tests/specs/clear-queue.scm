; Cancel leaves the current song and its queue intact. Clear removes both.
(test "clear-queue"
  (setup (audio-clock manual))
  (steps
    (await-work)
    (expect-announcements 0)
    (choose (segmented) "Queue")
    (click (button "Clear Queue"))
    (expect-tree (alert "Clear the queue?")
      (alert "Clear the queue?" :style warning
        (button "Cancel" :role cancel)
        (button "Clear" :role destructive)))
    (click (within (alert "Clear the queue?") (button "Cancel")))
    (expect-absent (alert "Clear the queue?"))
    (expect-visible (text "Queue · 1 song of 60"))
    (click (button "Clear Queue"))
    (click (within (alert "Clear the queue?") (button "Clear")))
    (expect-absent (alert "Clear the queue?"))
    (expect-visible (text "Cleared the queue."))
    (expect-announcement 1 "Cleared the queue." :politeness polite)
    (expect-announcements 1)
    (expect-visible (text "Queue · 0 songs of 60"))
    (expect-disabled (button "Clear Queue") true)))
