; Eight bands per draw, each a job on the one worker thread, drawn in order.
; Give the recorder a sample of the same thread before and after the second draw.
(test "draw"
  (setup
    (worker-pool 1))
  (steps
    (expect-text (progress "Render progress") "0/8")
    (expect-text (spinner "Worker activity") "idle")
    (choose "Fast")
    (click (button "Draw"))
    (await-work)
    (wait 250)
    (click (button "Draw"))
    (await-work)
    (wait 250)
    (expect-workers :limit 1 :live 1 :running 0 :queued 0 :started 1 :answered 16 :lost 0 :stopped 0 :timed-out 0 :dropped 0)
    (expect-text (progress "Render progress") "8/8")
    (expect-text (spinner "Worker activity") "idle")
    (expect-text (text "Drawn: 8 bands.") "Drawn: 8 bands.")
    (screenshot "readme")
    (expect-dump (window :width 600 :height 524
                   (vstack :views 1
                     (vstack :views 2
                       (hstack :views 3
                         (text "Workers" :text-style title2 :weight semibold)
                         (spacer)
                         (text "Roc jobs off the main thread" :color secondary-label :text-style caption1))
                       (vstack :views 2
                         (hstack :views 3
                           (spacer)
                           (segmented :items ("Mandelbrot" "Lab" "March" "Posts") :selected "Mandelbrot")
                           (spacer))
                         (vstack :views 3
                           (hstack :views 6
                             (button "Draw")
                             (button "Cancel" :enabled #f)
                             (button "Zoom In")
                             (button "Reset")
                             (spacer)
                             (segmented :items ("Fast" "Fine" "Extreme") :selected "Fast"))
                           (hstack :views 4
                             (progress "Render progress" 8/8)
                             (text "Drawn: 8 bands." :text-style callout)
                             (spacer)
                             (spinner "Worker activity" idle))
                           (box :fill adaptive:142326:142326
                             (text ".............:::::::::::::::::::::::::------------====+------:::::::::::\n............:::::::::::::::::::::::--------------==+==---------:::::::::\n...........::::::::::::::::::::::--------------=+*#@%+*=---------:::::::\n..........:::::::::::::::::::::---------------==+@@@@@*=----------::::::\n.........:::::::::::::::::::-----------==+===*=*++@@@+===+==--=+---:::::\n.........:::::::::::::::::-------------==#@%*@@@@@@@@@@@@@@=***+=---::::\n........::::::::::::::---------------====@@@@@@@@@@@@@@@@@@@@@+=-----:::\n........:::::::::------==-----------==+@@@@@@@@@@@@@@@@@@@@@@@@==----:::\n.......:::::-----------=+====+=======*@@@@@@@@@@@@@@@@@@@@@@@@@@*=----::\n.......::---------------==*@**@@@+===*@@@@@@@@@@@@@@@@@@@@@@@@@@=-----::\n.......:------------====*%@@@@@@@@@++@@@@@@@@@@@@@@@@@@@@@@@@@@#=------:\n.......------------==++++@@@@@@@@@@@*@@@@@@@@@@@@@@@@@@@@@@@@@@=-------:\n.......@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@==--------:\n.......------------==++++@@@@@@@@@@@*@@@@@@@@@@@@@@@@@@@@@@@@@@=-------:\n.......:------------====*%@@@@@@@@@++@@@@@@@@@@@@@@@@@@@@@@@@@@#=------:\n.......::---------------==*@**@@@+===*@@@@@@@@@@@@@@@@@@@@@@@@@@=-----::\n.......:::::-----------=+====+=======*@@@@@@@@@@@@@@@@@@@@@@@@@@*=----::\n........:::::::::------==-----------==+@@@@@@@@@@@@@@@@@@@@@@@@==----:::\n........::::::::::::::---------------====@@@@@@@@@@@@@@@@@@@@@+=-----:::\n.........:::::::::::::::::-------------==#@%*@@@@@@@@@@@@@@=***+=---::::\n.........:::::::::::::::::::-----------==+===*=*++@@@+===+==--=+---:::::\n..........:::::::::::::::::::::---------------==+@@@@@*=----------::::::\n...........::::::::::::::::::::::--------------=+*#@%+*=---------:::::::\n............:::::::::::::::::::::::--------------==+==---------:::::::::" :color adaptive:aff2dc:aff2dc :design monospaced :font-size 10))))))))))
