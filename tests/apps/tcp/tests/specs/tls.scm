; A conversation over TLS, and the servers that it turns down. The first of those is the
; server of the conversation without its root, so it must not inherit the trust from before.
(test "tls"
  (setup (worker-pool 1) (live-effects tcp))
  (steps
    (click (button "Over TLS"))
    (await-work)
    (expect-visible (text "one\n\nthree"))
    (click (button "Not trusted"))
    (await-work)
    (expect-visible (text "Err(Tls(UnknownIssuer))\nErr(Tls(NameMismatch))\nErr(Tls(InvalidRoots))"))
    (expect-handles :connection 0)))
