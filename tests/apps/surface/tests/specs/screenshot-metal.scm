; Capture the trail at the same frame as its opaque red probe.
(test "screenshot-metal"
  (steps
    (require-metal)
    (renderer metal)
    (choose "Echo")
    (window-size 600 300)
    (frame 100)
    (frame 100)
    (screenshot "trail")
    (expect-probe (surface "Visualizer") 30 30 :r 100 :g 0 :b 0 :a 100)
    (expect-probe (surface "Visualizer") 45 30 :r 100 :g 0 :b 0 :a 50)))
