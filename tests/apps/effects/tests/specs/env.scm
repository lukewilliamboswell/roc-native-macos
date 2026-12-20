(test "boot reads only declared setup variables using exact names"
  (setup
    (env "MACOS_FIXTURE_FLAG" "")
    (env "macos_fixture_flag" "lowercase")
    (env "MACOS_FIXTURE_é" "composed")
    (env "MACOS_FIXTURE_é" "decomposed")
    (env "MACOS_FIXTURE_UNDECLARED" "ignored"))
  (steps
    (expect-visible (text "Uppercase: empty"))
    (expect-visible (text "Lowercase: lowercase"))
    (expect-visible (text "Composed: composed"))
    (expect-visible (text "Decomposed: decomposed"))
    (expect-visible (text "Undeclared: missing"))
    (reload)
    (expect-visible (text "Uppercase: empty"))))
