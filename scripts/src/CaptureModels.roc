import Trace

## Register model-specific encodings here. Trace checks ordering and renders
## the same Quint capture interface for every registered model.
CaptureModels := [].{
	schemas : List(Trace.Schema)
	schemas = [CaptureModels.handle_table, CaptureModels.service_requests]

	service_requests : Trace.Schema
	service_requests = {
		model: "service_requests",
		constants: ["IDS", "POSTED_BOUND"],
		valid_snapshot: CaptureModels.denial_snapshot,
		check_action: CaptureModels.denial_action,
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

	handle_table : Trace.Schema
	handle_table = {
		model: "handle_table",
		constants: ["CAPACITY"],
		valid_snapshot: CaptureModels.handle_snapshot,
		check_action: CaptureModels.handle_action,
	}

	handle_snapshot : List(I64) -> Bool
	handle_snapshot = |args| match args.first() {
		Ok(capacity) if capacity > 0 and capacity <= 64 => {
			n = capacity.to_u64_wrap()
			match args.get(2 * n + 1) {
				Ok(free) if free >= 0 and free <= capacity =>
					args.len() >= 2 * n + 2 + free.to_u64_wrap() and args.len() <= 3 * n + 2
				_ => Bool.False
			}
		}
		_ => Bool.False
	}

	handle_action : Str, List(I64) -> [Valid, Malformed, Unknown]
	handle_action = |action, args| {
		arity = match action {
			"mint" | "route" | "releaseUnsent" => 3
			"held" => 5
			"update" => 6
			"discard" => 0
			"drainReleased" => return if (args.len() % 3 == 0) Valid else Malformed
			_ => return Unknown
		}
		if (args.len() == arity) Valid else Malformed
	}
}

expect CaptureModels.handle_snapshot([1, 0, 0, 1, 0])
expect !CaptureModels.handle_snapshot([1, 0, 0, 1])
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
