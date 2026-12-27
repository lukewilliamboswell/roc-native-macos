# Folder fixture

Check the folder panel, a listing, and which paths a folder opens,
against `tests/fixtures/release`. `FoldersTests` has the links, which this
repository doesn't keep as files. From the repository root with the platform built, run

```sh
FIXTURES=folders blueprint run check -- fixtures
```
