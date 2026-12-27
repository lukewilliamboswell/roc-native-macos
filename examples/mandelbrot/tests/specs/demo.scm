(demo "Mandelbrot demo"
  (setup (worker-pool 2))
  (steps
    (wait 850)
    (choose (dropdown) "Elephant Valley")
    (wait 950)
    (choose (dropdown) "Triple Spiral")
    (wait 950)
    (choose (dropdown) "Seahorse Valley")
    (wait 1350)
    (click (button "Zoom In"))
    (wait 1000)
    (press "cmd+0" :heard true)
    (wait 750)))
