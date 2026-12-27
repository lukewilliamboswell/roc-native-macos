; A token field shows the accepted list after a refused removal and a rewrite.
(test "controlled tokens"
  (setup (local-storage "gallery-page" "tokens"))
  (steps
    (expect-tab-order (token-field "Required") (token-field "By length"))
    (expect-accessible (token-field "Required") :role text-field :label "Required" :enabled true)
    (expect-accessible (token-field "Read only") :role text-field :label "Read only" :enabled false)
    (expect-disabled (token-field "Read only") true)
    (expect-tree (token-field 3) (token-field "Read only" :tokens ("Locked") :enabled #f))
    (remove-token (token-field "Required") "Keep")
    (expect-tokens (token-field "Required") "Keep")
    (focus (token-field "By length"))
    (expect-focused (token-field "By length"))
    (add-token (token-field "By length") "one")
    (add-token (token-field "By length") "four")
    (expect-tokens (token-field "By length") "one" "four" "three")
    (expect-focused (token-field "By length"))
    (submit (token-field "By length"))
    (expect-visible (text "Submitted"))))
