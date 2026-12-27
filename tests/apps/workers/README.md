# Workers fixture

The drawing screen exercises cancellation and worker CPU sampling.
The Lab runs crash, timeout, shutdown and file preparation scenarios.
The March screen follows a job's reports, and runs jobs that write their input
while they read it.
The `crash` spec also runs in the build matrix.

From a checkout with the host and fixture apps built, run

```sh
FIXTURES="workers worker-resources" blueprint run check -- fixtures
```

The separate `worker-resources` fixture covers reactive worker resources,
conditional execution and gathering results in order.
