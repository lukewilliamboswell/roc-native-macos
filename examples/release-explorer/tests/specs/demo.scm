; Run with the recording build and local fixture server in scripts/record_demos.roc.
(demo "demo"
  (setup (live-effects http))
  (steps
    (window-size 870 510)
    (wait 800)
    (click (button "Load"))
    (wait 900)
    (await-work)
    (wait 1800)
    (click (button "0.1.0-RC2"))
    (wait 1400)
    (click (button "0.1.0_RC1"))
    (wait 1300)))
