; Shaders with OnDemand pacing. Nothing is on the frame clock, and each change draws one frame.
(test "shader-on-demand-metal"
  (steps
    (require-metal)
    (renderer metal)
    (window-size 600 300)
    (set-media "(prefers-reduced-motion: reduce)" true)
    (expect-surfaces :shown 1 :ticking 0)
    (choose "Shaders")
    (choose "Param")
    (expect-visible (text "Shaders: running"))
    (expect-probe (surface "Visualizer") 200 100 :r 0 :g 0 :b 0 :a 100)
    ; A param that reads a source.
    (step-source "synthetic.level" 4)
    (expect-probe (surface "Visualizer") 200 100 :r 50 :g 0 :b 0 :a 100)
    ; A new size.
    (window-size 800 300)
    (expect-probe (surface "Visualizer") 600 100 :r 50 :g 0 :b 0 :a 100)
    ; A warp takes a step for each change, and none for a repaint.
    (choose "Warp")
    (window-size 600 300)
    (expect-probe (surface "Visualizer") 30 30 :r 100 :g 0 :b 0 :a 100)
    (expect-probe (surface "Visualizer") 70 30 :r 0 :g 0 :b 0 :a 0)
    (repaint)
    (repaint)
    (expect-probe (surface "Visualizer") 70 30 :r 0 :g 0 :b 0 :a 0)
    ; An animated shader that stops keeps its picture.
    (set-media "(prefers-reduced-motion: reduce)" false)
    (expect-surfaces :ticking 1)
    (frame 100)
    (frame 100)
    (expect-probe (surface "Visualizer") 70 30 :r 100 :g 0 :b 0 :a 100)
    (set-media "(prefers-reduced-motion: reduce)" true)
    (expect-surfaces :ticking 0)
    (expect-visible (text "Shaders: running"))
    (expect-probe (surface "Visualizer") 70 30 :r 100 :g 0 :b 0 :a 100)
    ; So does a trail without a shader.
    (choose "Echo")
    (set-media "(prefers-reduced-motion: reduce)" false)
    (click (button "Clear trail"))
    (frame 100)
    (frame 100)
    (expect-probe (surface "Visualizer") 45 30 :r 100 :g 0 :b 0 :a 50)
    (set-media "(prefers-reduced-motion: reduce)" true)
    (expect-probe (surface "Visualizer") 45 30 :r 100 :g 0 :b 0 :a 50)
    ; Without either, Core Graphics draws.
    (choose "Bands")
    (expect-probe (surface "Visualizer") 70 30 :r 0 :g 0 :b 0 :a 0)))
