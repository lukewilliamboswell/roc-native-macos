; Add two layers of the same kind. The pull-down keeps its own title.
(test "add a layer from a menu button"
  (steps
    (select (list-row "Spectrum Bars"))
    (click (button "Edit"))
    (expect-absent (disclosure "Layer 2"))
    ; Each layer has a kind, a palette and a mapping dropdown.
    (menu-button (menu-button "Add Layer") "Ring")
    (scroll-to (disclosure "Layer 2"))
    (expect-visible (disclosure "Layer 2"))
    (expect-text (dropdown 4) "Ring")
    (menu-button (menu-button "Add Layer") "Ring")
    (scroll-to (disclosure "Layer 3"))
    (expect-visible (disclosure "Layer 3"))
    (expect-text (dropdown 7) "Ring")))
