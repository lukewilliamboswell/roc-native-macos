; An edit can repair an invalid expected value without opening a file. The
; window keeps its size when a message appears.
(test "not-a-digest"
  (steps
    (fill (text-field "Expected SHA-256") "abc")
    (expect-visible (text "A SHA-256 digest needs 64 hex digits and this has 3."))
    (expect-work (window-resize = 0))
    (fill (text-field "Expected SHA-256") "aa?")
    (expect-visible (text "Replace ‘?’ with a hex digit (0–9 or a–f)."))
    (fill (text-field "Expected SHA-256") "db63d1790f91ee7b4a53c5ddbe554d5338f089c478f8a0a4432c0d2e03d9e55c")
    (expect-absent (text "Replace ‘?’ with a hex digit (0–9 or a–f)."))
    (await-work)))
