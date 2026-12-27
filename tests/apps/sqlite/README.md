# SQLite fixture

Each button runs a worker job that opens a database, and the page shows what the
job answered. A person can also open a database file, which the job reads.

From a checkout with the host and fixture apps built, run

```sh
FIXTURES="sqlite" blueprint run check -- fixtures
```
