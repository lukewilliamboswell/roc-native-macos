# Raw HTTP fixture

Exercise cancellation, status, progress, timeout, grant denial and uploads with the
specs in `tests/specs`. Run `blueprint run check -- fixtures` from the checkout.

The URL field starts at `https://example.com` or the declared `HTTP_FETCH_URL`.
The app can reach only the origins in its HTTP grant. `macos.json` allows plain HTTP to
`printer.invalid`, a name that nobody can own, and without that line the app does not start. The manual demo
uses the local fixture server described in `docs/checking.adoc`.

See [Release Explorer](../../../examples/release-explorer) for a full app using a JSON API.
