# Raw HTTP fixture

Exercise cancellation, status, progress, timeout and grant denial with the
specs in `tests/specs`. Run `blueprint run check -- fixtures` from the checkout.

The URL field starts at `https://example.com` or the declared `HTTP_FETCH_URL`.
The app can reach only the three origins in its HTTP grant. The manual demo
uses the local fixture server described in `docs/checking.adoc`.

See [Releases](../../../examples/releases) for a full app using a JSON API.
