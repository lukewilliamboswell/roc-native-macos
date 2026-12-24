# App Sandbox fixture

Check what the platform does with files, databases and a local server, for a run in the App
Sandbox. The spec drives the same app outside the sandbox. The `bundle` stage
packages it and reads the entitlements of its signature, and does not start it,
because the first start of a sandboxed app makes a container in
`~/Library/Containers`. The Deep workflow starts it, on a Mac that is thrown away.
