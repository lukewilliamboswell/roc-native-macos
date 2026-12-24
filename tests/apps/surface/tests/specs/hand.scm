; The chart notes each thing that it hears, in units of its 300 by 100 scene.
(test "hand"
  (steps
    (choose (segmented "Surface mode") "Chart")
    (window-size 640 340)
    ; The chart hears its new size once.
    (expect-work (roc-turn = 1))
    ; One press, the first movement at once, the rest of them together, and one release.
    (drag (surface "Library visits") 100 50 180 90 20)
    (expect-work (roc-turn = 4))
    ; A place that doesn't move is a click.
    (drag (surface "Library visits") 100 50 100 50)
    (expect-work (roc-turn = 2))
    ; The wheel turns twice more before the display shows anything. Those two are one turn, and
    ; the key comes after it.
    (at-once
      (wheel (surface "Library visits") 100 50 0 1 :lines)
      (wheel (surface "Library visits") 100 50 0 2 :lines)
      (wheel (surface "Library visits") 100 50 0 3 :lines)
      (press "k" :heard true))
    (expect-work (roc-turn = 2))
    (wheel (surface "Library visits") 100 50 16 -8)
    (wheel (surface "Library visits") 100 50 0 -32 :flick)
    (press "k" :heard true)
    ; The key stopped the flick.
    (wheel (surface "Library visits") 100 50 0 -32 :flick)
    (expect-work (roc-turn = 0))
    ; A click in another view comes after what the hand did here.
    (at-once
      (wheel (surface "Library visits") 100 50 1 0 :lines)
      (wheel (surface "Library visits") 100 50 1 0 :lines)
      (wheel (surface "Library visits") 100 50 1 0 :lines)
      (click (checkbox "Next week")))
    (pinch (surface "Library visits") 100 50 150)
    ; Of the places on the way the chart hears the last. The key comes after it.
    (at-once
      (hover (surface "Library visits") 100 50)
      (hover (surface "Library visits") 150 50)
      (hover (surface "Library visits") 200 50)
      (press "k" :heard true))
    (expect-work (roc-turn = 2))
    (hover (surface "Library visits") 200 50)
    (expect-work (roc-turn = 0))
    (leave)
    (expect-work (roc-turn = 1))
    (expect-dump (window :width 640 :height 650
                   (vstack :views 1
                     (vstack :views 7
                       (segmented :items ("Scope" "Echo" "Bands" "Shaders" "Gallery" "Chart") :selected "Chart")
                       (surface "Library visits" :width 600 :height 160 :pacing on-demand :regions 3
                         (space :fit 0.0 0.0 300.0 100.0 :scale 1.600 :offset 60.0 0.0)
                         (fill blue 12.0,60.0 88.0,60.0 88.0,100.0 12.0,100.0 close)
                         (fill blue 112.0,70.0 188.0,70.0 188.0,100.0 112.0,100.0 close)
                         (fill blue 212.0,20.0 288.0,20.0 288.0,100.0 212.0,100.0 close)
                         (text "Monday" adaptive:ffffff:ffffff 11.0 50.0,100.0 :anchor bottom :max-width 76.0)
                         (text "Tuesday" adaptive:ffffff:ffffff 11.0 150.0,100.0 :anchor bottom :max-width 76.0)
                         (text "Wednesday" adaptive:ffffff:ffffff 11.0 250.0,100.0 :anchor bottom :max-width 76.0))
                       (text "Monday 40 · Tuesday 30 · Wednesday 80")
                       (text "600 by 160 points")
                       (checkbox "Next week" :checked #t)
                       (text "press 25,31.25\ndrag from 25,31.25 by 2.5,1.25 to 27.5,32.5\ndrag from 25,31.25 by 47.5,23.75 to 75,56.25\nend of drag 75,56.25\npress 25,31.25\nclick 25,31.25\nlines 0,1 at 25,31.25\nlines 0,5 at 25,31.25\nkey\npoints 10,-5 at 25,31.25\npoints 0,-20 at 25,31.25\nkey\nlines 1,0 at 25,31.25\nlines 2,0 at 25,31.25\nnext week\nzoom 1.5 at 25,31.25\nover 25,31.25\nover 87.5,31.25\nkey\noutside")
                       (shortcut)))))))
