; The address book opens on the sample directory. Browse, then edit a card.
(demo "contacts demo"
  (setup (live-effects))
  (steps
    (wait 800)
    (fill (toolbar-search) "Lisbon")
    (wait 600)
    (fill (toolbar-search) "Alma Ruiz")
    (wait 400)
    (select (list-row "Alma Ruiz"))
    (wait 1100)
    (click (button "Edit"))
    (wait 750)
    (choose (combo-box "City") "Paris")
    (wait 650)
    (click (button "Cancel"))
    (wait 900)
    (clear (toolbar-search))
    (wait 1100)))
