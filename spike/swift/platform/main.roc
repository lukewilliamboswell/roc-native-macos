## Stage B's platform: a job, and one hosted function that waits.
platform ""
	requires {
		job! : U64, U64 => U64
	}
	exposes [Host]
	packages {}
	provides { "roc_job": job_for_host! }
	hosted {
		"host_sleep": Host.sleep!,
	}
	targets: {
		inputs_dir: "targets/",
		arm64mac: { inputs: ["libhost.a", app] },
	}

import Host

job_for_host! : U64, U64 => U64
job_for_host! = |kind, arg| job!(kind, arg)
