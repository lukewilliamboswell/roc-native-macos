import Trace

## Register model-specific encodings here. Trace checks ordering and renders
## the same Quint capture interface for every registered model.
CaptureModels := [].{
	schemas : List(Trace.Schema)
	schemas = [CaptureModels.handle_table, CaptureModels.service_requests, CaptureModels.effect_records, CaptureModels.frame_records, CaptureModels.worker_pool]

	worker_pool : Trace.Schema
	worker_pool = {
		model: "worker_pool",
		constants: ["LIMIT"],
		valid_snapshot: CaptureModels.pool_snapshot,
		check_action: CaptureModels.pool_action,
	}

	## The limit, seven counters, the resumes and the workers that are leaving
	## come first. Then six integers a job, four a worker, and three lists, each
	## part with its count before it.
	pool_snapshot : List(I64) -> Bool
	pool_snapshot = |args| match args {
		[limit, started, answered, lost, stopped, timed_out, dropped, retired, resumes, leaving, .. as parts] =>
			limit > 0 and started >= stopped and [answered, lost, stopped, timed_out, dropped, retired, resumes, leaving].all(|count| count >= 0) and [6, 4, 1, 1, 1].fold(
				Ok(parts),
				|rest, width| match rest {
					Ok([count, .. as items]) if count >= 0 and count.to_u64_wrap() <= items.len() // width =>
						Ok(items.drop_first(count.to_u64_wrap() * width))
					_ => Err({})
				},
			) == Ok([])
		_ => Bool.False
	}

	pool_action : Str, List(I64) -> [Valid, Malformed, Unknown]
	pool_action = |action, args| {
		arity = match action {
			"submit" => 3
			"answered" => 4
			"forgot" | "parked" | "resumed" | "cancel" | "timedOut" | "overran" | "release" => 1
			"pump" | "left" | "teardown" => 0
			_ => return Unknown
		}
		if (args.len() == arity) Valid else Malformed
	}

	frame_records : Trace.Schema
	frame_records = {
		model: "frame_records",
		constants: ["FRAMES"],
		valid_snapshot: CaptureModels.frame_snapshot,
		check_action: CaptureModels.frame_action,
	}

	frame_snapshot : List(I64) -> Bool
	frame_snapshot = |args| match args {
		[1, id, surface] => id > 0 and surface > 0
		_ => Bool.False
	}

	frame_action : Str, List(I64) -> [Valid, Malformed, Unknown]
	frame_action = |action, args| match action {
		"frame"
		| "skippedFrame"
		| "noDrawable"
		| "presentedPosted"
		| "gpuPosted"
		| "presented"
		| "gpu"
		| "retire"
		| "stop" =>
			match args {
				[id, surface] if id > 0 and surface > 0 => Valid
				_ => Malformed
			}
		_ => Unknown
	}

	effect_records : Trace.Schema
	effect_records = {
		model: "effect_records",
		constants: ["IDS"],
		valid_snapshot: CaptureModels.effect_snapshot,
		check_action: CaptureModels.effect_action,
	}

	effect_identity : I64, I64 -> Bool
	effect_identity = |id, kind| id <= 4294967295 and kind >= 0 and kind <= 65535

	effect_snapshot : List(I64) -> Bool
	effect_snapshot = |args| match args {
		[1, id, kind] => CaptureModels.effect_identity(id, kind)
		_ => Bool.False
	}

	effect_action : Str, List(I64) -> [Valid, Malformed, Unknown]
	effect_action = |action, args| match action {
		"effect"
		| "startWork"
		| "post"
		| "progressHttp"
		| "finishHttp"
		| "complete"
		| "workerReplied"
		| "timedOut"
		| "cancelEffect"
		| "send"
		| "teardownEffects"
		| "resultPosted"
		| "resultDelivered" =>
			match args {
				[id, kind, outcome] if CaptureModels.effect_identity(id, kind) and outcome >= 0 and outcome <= 5 => Valid
				_ => Malformed
			}
		_ => Unknown
	}

	service_requests : Trace.Schema
	service_requests = {
		model: "service_requests",
		constants: ["IDS", "POSTED_BOUND"],
		valid_snapshot: CaptureModels.request_snapshot,
		check_action: CaptureModels.request_action,
	}

	denial_snapshot : List(I64) -> Bool
	denial_snapshot = |args| match args {
		[1, 1, id, sequence, before] => id >= 0 and id <= 4294967295 and sequence > 0 and before >= -1
		_ => Bool.False
	}

	denial_action : Str, List(I64) -> [Valid, Malformed, Unknown]
	denial_action = |action, args| {
		arity = match action {
			"deny" => 4
			"denialDelivered" => 3
			"turn" | "cancelEffect" => 2
			_ => return Unknown
		}
		if (args.len() == arity) Valid else Malformed
	}

	request_snapshot : List(I64) -> Bool
	request_snapshot = |args| match args {
		[1, 1, id, sequence, kind, updates, phase, posted, progress] =>
			id >= 0 and id <= 4294967295 and sequence > 0 and kind >= 0 and kind <= 65535 and
				[0, 1].contains(updates) and phase >= 0 and phase <= 5 and [0, 1].contains(posted) and [0, 1].contains(progress)
		_ => CaptureModels.denial_snapshot(args)
	}

	request_action : Str, List(I64) -> [Valid, Malformed, Unknown]
	request_action = |action, args| match action {
		"effect" | "teardownEffects" | "progressHttpPosted" | "finishHttpPosted" | "deliverWorkPosted" | "fileAnswerPosted" | "storageAnswerPosted" =>
			match args {
				[id, sequence] if id >= 0 and id <= 4294967295 and sequence > 0 => Valid
				_ => Malformed
			}
		"progressHttp" | "finishHttp" | "expireHttp" | "deliverWork" | "fileAnswer" | "storageAnswer" | "fire" | "answer" =>
			match args {
				[id, sequence, tag, last, handles, delivered_id, delivered_sequence]
				if id >= 0 and id <= 4294967295 and sequence > 0 and tag >= 0 and tag <= 65535 and [0, 1].contains(last) and handles >= 0 and delivered_id >= 0 and delivered_id <= 4294967295 and delivered_sequence > 0 => Valid
				_ => Malformed
			}
		_ => CaptureModels.denial_action(action, args)
	}

	handle_table : Trace.Schema
	handle_table = {
		model: "handle_table",
		constants: ["CAPACITY"],
		valid_snapshot: CaptureModels.handle_snapshot,
		check_action: CaptureModels.handle_action,
	}

	handle_snapshot : List(I64) -> Bool
	handle_snapshot = |args| match args {
		[capacity, used, .. as rest] if capacity > 0 and capacity <= 4096 and used >= 0 and used <= capacity => {
			slots = 4 * used.to_u64_wrap()
			match (rest.get(slots), rest.get(slots + 1)) {
				(Ok(fresh), Ok(free)) if fresh >= 0 and fresh <= used and free >= 0 and free <= fresh => {
					queued = rest.len() - slots - 2
					queued >= free.to_u64_wrap() and queued <= fresh.to_u64_wrap()
				}
				_ => Bool.False
			}
		}
		_ => Bool.False
	}

	handle_action : Str, List(I64) -> [Valid, Malformed, Unknown]
	handle_action = |action, args| {
		arity = match action {
			"mint" | "receive" | "route" | "releaseUnsent" => 3
			"unpin" => 4
			"mintRefused" => 1
			"held" | "pin" => 5
			"update" => 6
			"discard" => 0
			"receiveRefused" => return Valid
			"send" | "sendRefused" | "drainReleased" | "closeDropped" => return if (args.len() % 3 == 0) Valid else Malformed
			_ => return Unknown
		}
		if (args.len() == arity) Valid else Malformed
	}
}

expect CaptureModels.handle_snapshot([4096, 0, 0, 0])
expect CaptureModels.handle_snapshot([4096, 1, 1, 0, 0, 0, 1, 1, 0])
expect !CaptureModels.handle_snapshot([1, 1, 1, 0, 0, 0, 1, 1])
expect !CaptureModels.handle_snapshot([4096, 1, 1, 0, 0, 0])
expect !CaptureModels.handle_snapshot([1, 2, 1, 0, 0, 0, 1, 0, 0, 0, 2, 0])
expect CaptureModels.handle_action("route", [0, 1, 1]) == Valid
expect CaptureModels.handle_action("drainReleased", [0, 1]) == Malformed
expect CaptureModels.handle_action("invented", []) == Unknown

expect CaptureModels.denial_snapshot([1, 1, 4294967295, 1, -1])
expect !CaptureModels.denial_snapshot([1, 1, 4294967296, 1, 0])
expect !CaptureModels.denial_snapshot([1, 1, 0, 0, 0])
expect !CaptureModels.denial_snapshot([1, 1, 0, 1, -2])
expect !CaptureModels.denial_snapshot([2, 1, 0, 1, -1])
expect !CaptureModels.denial_snapshot([1, 2, 0, 1, -1])
expect CaptureModels.denial_action("deny", [0, 1, 1, 1]) == Valid
expect CaptureModels.denial_action("denialDelivered", [0, 1, 253]) == Valid
expect CaptureModels.denial_action("turn", [0, 1]) == Valid
expect CaptureModels.denial_action("cancelEffect", [0]) == Malformed
expect CaptureModels.denial_action("send", []) == Unknown

expect CaptureModels.request_snapshot([1, 1, 7, 2, 8, 0, 1, 0, 0])
expect !CaptureModels.request_snapshot([1, 1, 7, 2, 8, 2, 1, 0, 0])
expect CaptureModels.request_action("fileAnswerPosted", [7, 2]) == Valid
expect CaptureModels.request_action("deliverWork", [7, 2, 10, 1, 2, 7, 1]) == Valid
expect CaptureModels.request_action("deliverWork", [7, 2, 10, 2, 2, 7, 1]) == Malformed

expect CaptureModels.effect_snapshot([1, -12, 107])
expect CaptureModels.effect_snapshot([1, 4294967295, 65535])
expect !CaptureModels.effect_snapshot([1, 4294967296, 65535])
expect !CaptureModels.effect_snapshot([1, 1, 65536])
expect !CaptureModels.effect_snapshot([2, 1, 8])
expect CaptureModels.effect_action("resultPosted", [1, 8, 5]) == Valid
expect CaptureModels.effect_action("resultDelivered", [1, 8, 6]) == Malformed
expect CaptureModels.effect_action("send", [0, 1]) == Malformed
expect CaptureModels.effect_action("invented", [1, 8, 0]) == Unknown

expect CaptureModels.frame_snapshot([1, 7, 4])
expect !CaptureModels.frame_snapshot([2, 7, 4])
expect !CaptureModels.frame_snapshot([1, 7, 0])
expect CaptureModels.frame_action("noDrawable", [7, 4]) == Valid
expect CaptureModels.frame_action("gpuPosted", [-7, 4]) == Malformed
expect CaptureModels.frame_action("gpu", [7, 4, 1]) == Malformed
expect CaptureModels.frame_action("invented", [7, 4]) == Unknown

expect CaptureModels.pool_snapshot([2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
expect CaptureModels.pool_snapshot([2, 1, 3, 0, 0, 0, 1, 0, 0, 0, 1, 7, 0, 0, 0, 1, 0, 1, 1, 7, 0, 0, 0, 0, 0])
expect !CaptureModels.pool_snapshot([2, 1, 0, 0, 0, 0, 0, 0, 0, 0, 2, 7, 0, 0, 0, 1, 0])
expect !CaptureModels.pool_snapshot([2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 4])
expect !CaptureModels.pool_snapshot([2, 1, -1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
expect CaptureModels.pool_action("submit", [7, 0, 1]) == Valid
expect CaptureModels.pool_action("pump", [1]) == Malformed
expect CaptureModels.pool_action("admit", [1]) == Unknown
