(test "layer-colour"
  (steps
    (select (list-row "Spectrum Bars"))
    (click (button "Edit"))
    (expect-text (dropdown 2) "Ice")
    (expect-text (color-well "Layer 1 colour 1") "2e7dff")
    (pick (color-well "Layer 1 colour 1") "ff9500")
    (expect-text (color-well "Layer 1 colour 1") "ff9500")
    (expect-text (color-well "Layer 1 colour 2") "7cf0ff")
    (expect-text (dropdown 2) "Custom")))
