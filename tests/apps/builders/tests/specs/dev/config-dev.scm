; The dev variant embeds a different caption at compile time.
(test "config dev"
  (steps
    (expect-visible (text "Builder development config"))))
