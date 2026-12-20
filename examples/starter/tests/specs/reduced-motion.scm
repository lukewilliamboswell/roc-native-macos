; Reduce Motion pauses the display link. Opt in without changing the system.
(test "reduced-motion"
  (setup
    (audio-clock manual)
    (initial-media "(prefers-reduced-motion: reduce)" true))
  (steps
    (await-work)
    (expect-visible (button "Show motion"))
    (expect-media-subscriptions "(prefers-reduced-motion: reduce)" 1)
    (frame)
    (expect-surfaces :shown 1 :ticking 0)
    (click (button "Show motion"))
    (frame)
    (expect-surfaces :shown 1 :ticking 1)
    (click (button "Hide motion"))
    (set-media "(prefers-reduced-motion: reduce)" false)
    (expect-absent (button "Show motion"))
    (frame)
    (expect-surfaces :shown 1 :ticking 1)
    (set-media "(prefers-reduced-motion: reduce)" true)
    (expect-visible (button "Show motion"))
    (expect-media-subscriptions "(prefers-reduced-motion: reduce)" 1)))
