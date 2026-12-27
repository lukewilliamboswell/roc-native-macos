# File Inspector fixture

Check the file picker, drag and drop, text preview, SHA-256 digest,
object URL and Save Copy panel against `tests/fixtures/hello.txt`,
what each kind of copy leaves on the clipboard, and what the app opens in other
apps or shows in Finder.
From the repository root with the platform built, run

```sh
FIXTURES=files blueprint run check -- fixtures
```

The app example for checking downloads is [Checksum](../../../examples/checksum).
