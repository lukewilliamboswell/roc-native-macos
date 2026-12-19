import Trace

## Register model-specific encodings here. Trace checks ordering and renders
## the same Quint capture interface for every registered model.
CaptureModels := [].{
	schemas : List(Trace.Schema)
	schemas = [CaptureModels.handle_table]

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
