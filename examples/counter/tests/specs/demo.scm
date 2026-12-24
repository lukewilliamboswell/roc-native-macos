; The clicks and keys from the Write an app tutorial.
(demo "counter demo"
  (setup
    (live-effects))
  (steps
    (wait 900)
    (click (button "Increase")) (wait 450)
    (click (button "Increase")) (wait 900)
    (click (button "Reset")) (wait 900)
    (press "ArrowUp") (wait 450)
    (press "=") (wait 450)
    (press "ArrowDown") (wait 450)
    (press "-") (wait 900)
    (press "ArrowUp") (wait 450)
    (press "cmd+0") (wait 1500)))
