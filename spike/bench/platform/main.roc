## The bench platform of the coroutine spike: the smallest platform whose
## host runs a Roc job on a zio coroutine (or, as the baseline, on a thread
## of its own). The job is `job!`; its hosted functions wait.
platform ""
	requires {
		job! : U64, U64 => U64
	}
	exposes [Host]
	packages {}
	provides { "roc_job": job_for_host! }
	hosted {
		"host_await": Host.await!,
		"host_gate": Host.gate!,
		"host_note": Host.note!,
		"host_read": Host.read!,
		"host_send": Host.send!,
		"host_sleep": Host.sleep!,
		"host_socket": Host.socket!,
		"host_swap": Host.swap!,
		"host_timer": Host.timer!,
		"host_wait": Host.wait!,
	}
	targets: {
		inputs_dir: "targets/",
		arm64mac: { inputs: ["libhost.a", app] },
		x64mac: { inputs: ["libhost.a", app] },
	}

import Host

## One job: its kind and its argument; the answer is a number.
job_for_host! : U64, U64 => U64
job_for_host! = |kind, arg| job!(kind, arg)
