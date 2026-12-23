# Clocks fixture

Worker jobs read the wall clock, take marks, draw random bytes and hand a mark
on to a later job. A spec reads the same values in every run.

```sh
FIXTURES=clocks blueprint run check -- fixtures
```
