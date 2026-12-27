## Runs Roc code in the jobs of the worker runtime, for the test of a job's
## switch (host/zig/src/preempt_roc.c), which is the host.
platform ""
	requires {
		main : { kind : U64, turns : U64 } -> U64
	}
	exposes []
	packages {}
	provides { "roc_switch_job": job_for_host }
	targets: {
		inputs_dir: "targets/",
		arm64mac: { inputs: ["libhost.a", app] },
		x64mac: { inputs: ["libhost.a", app] },
	}

job_for_host : U64, U64 -> U64
job_for_host = |kind, turns| main({ kind, turns })
