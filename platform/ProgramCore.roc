import engine.Engine as Shared
import engine.EngineHost
import Boot
import Environment
import HostEffects
import ServiceWire
import WorkerRuntime

## The macOS program owns its declarations and validates boot facts before
## handing them to the pure engine. It stores no mounted application data.
ProgramCore := [].{

	## The shared program builder plus the platform declarations and worker registrations.
	Program(st) :: {
		shared : Shared.Program(st),
		snapshot_declarations : List(U8),
		workers : List(WorkerRuntime.Registration),
		worker_names : List(Str),
	}.{

		## Register the worker tasks the program's requests may use.
		with_workers : Program(st), List(WorkerRuntime.Registration) -> Program(st)
		with_workers = |held, registrations| {
			combined = held.workers.concat(registrations)
			catalogue = match WorkerRuntime.catalogue(combined) {
				Ok(task_names) => task_names
				Err(err) => crash WorkerRuntime.format_catalogue_error(err)
			}
			{ ..held, workers: combined, worker_names: catalogue }
		}

	}

	## An app can omit boot facts while still supplying a view.
	program : (() -> Shared.Elem(Shared.Root)) -> Program({})
	program = |view| ProgramCore.program_boot({}, |_| view())

	## Initialize directly from the sample taken at mount.
	program_boot : Boot.ProgramProps, (Boot.Facts -> Shared.Elem(Shared.Root)) -> Program({})
	program_boot = |props, view| wrap(props, EngineHost.program_raw({ max_inflight: props.max_inflight }, |bytes| view(boot_facts(props, bytes))))

	## Store and view receive the same checked boot sample.
	program_store : Boot.ProgramProps, (Boot.Facts -> Shared.Store(st, h)), (Boot.Facts -> Shared.Elem(Shared.StoreRoot(st))) -> Program(st)
	program_store = |props, start, view| wrap(
		props,
		EngineHost.program_raw_store(
			{ max_inflight: props.max_inflight },
			|bytes| {
				facts = boot_facts(props, bytes)
				{ start: start(facts), view: view(facts) }
			},
		),
	)

	## Validate boot input without making live facts available to the first frame.
	program_startup : Boot.ProgramProps, Shared.Entries(route), (route -> Shared.Elem(Shared.Root)) -> Program({})
	program_startup = |props, entries, view| wrap(
		props,
		EngineHost.program_startup(
			{ max_inflight: props.max_inflight },
			entries,
			{
				check: |bytes| {
					_ = boot_facts(props, bytes)
					{}
				},
				view,
			},
		),
	)

	## The fixed route constructs both the initial store and the view.
	program_startup_store : Boot.ProgramProps, Shared.Entries(route), (route -> Shared.Store(st, h)), (route -> Shared.Elem(Shared.StoreRoot(st))) -> Program(st)
	program_startup_store = |props, entries, start, view| wrap(
		props,
		EngineHost.program_startup_store(
			{ max_inflight: props.max_inflight },
			entries,
			{
				check: |bytes| {
					_ = boot_facts(props, bytes)
					{}
				},
				start,
				view,
			},
		),
	)

	## Check the default page with an empty boot sample. Calling this in a
	## top-level constant checks the mount at compile time, including the
	## platform's service declarations. The result is the command batch size.
	mounts : Program(st) -> U64
	mounts = |program_to_check| {
		(_, commands, _) = (ProgramCore.driver(program_to_check).init)([])
		commands.len()
	}

	## Bind the engine driver with platform declarations and service checks.
	driver : Program(st) -> EngineHost.Driver(st)
	driver = engine_driver

	## Deliver an event or a service answer in a turn of its own. The host and
	## the driver both deliver through this and the next two functions, which
	## add what this program declares to an answer of its environment service.
	deliver_event : Program(st), EngineHost.App(st), List(U8), List(U8), U32, U32, List(U8) -> (EngineHost.App(st), List(U8), List(U8))
	deliver_event = |Program.({ snapshot_declarations, .. }), state, cmds, work, node, handler, record| EngineHost.deliver_event(state, cmds, work, node, handler, prepared(snapshot_declarations, node, record))

	## Deliver an event or a service answer that brings resources.
	deliver_handles : Program(st), EngineHost.App(st), List(U8), List(U8), U32, U32, List(U8), List(Box(U64)) -> (EngineHost.App(st), List(U8), List(U8))
	deliver_handles = |Program.({ snapshot_declarations, .. }), state, cmds, work, node, handler, record, handles| EngineHost.deliver_handles(state, cmds, work, node, handler, prepared(snapshot_declarations, node, record), handles)

	## Run the handler of a service answer in a turn that answers share.
	collect_answer : Program(st), EngineHost.App(st), U32, List(U8), List(Box(U64)) -> EngineHost.App(st)
	collect_answer = |Program.({ snapshot_declarations, .. }), state, request, record, handles| EngineHost.collect_answer(state, request, prepared(snapshot_declarations, 0xffffffff, record), handles)

	## The worker catalogue a worker thread uses without mounting a window.
	workers : Program(st) -> List(WorkerRuntime.Registration)
	workers = |Program.({ workers: catalogue, .. })| catalogue

}

engine_driver : ProgramCore.Program(st) -> EngineHost.Driver(st)
engine_driver = |program| {
	ProgramCore.Program.({ shared, worker_names, .. }) = program
	checked = EngineHost.with_service_check(
		shared,
		|kind, bytes| WorkerRuntime.check(worker_names, kind, bytes).map_err(WorkerRuntime.format_check_error),
	)
	plain = EngineHost.driver(checked)
	do_init = plain.init
	{
		..plain,
		init: |boot| {
			if boot.first() == Ok(13) {
				crash "contract: boot section 1 (location) missing section"
			}
			do_init(boot)
		},
		event: |state, cmds, work, node, handler, record| ProgramCore.deliver_event(program, state, cmds, work, node, handler, record),
		handles: |state, cmds, work, node, handler, record, handles| ProgramCore.deliver_handles(program, state, cmds, work, node, handler, record, handles),
		collect: |state, request, record, handles| ProgramCore.collect_answer(program, state, request, record, handles),
	}
}

prepared : List(U8), U32, List(U8) -> List(U8)
prepared = |snapshot_declarations, node, record| if (node == 0xffffffff) Environment.prepare_result(snapshot_declarations, record) else record

wrap : Boot.ProgramProps, Shared.Program(st) -> ProgramCore.Program(st)
wrap = |props, raw| {
	if props.zone_days > 7305 {
		crash "contract: ProgramProps.zone_days must be at most 7305"
	}
	media = match Boot.media_catalogue(props.media) {
		Ok(queries) => queries
		Err(err) => crash Boot.format_media_catalogue_error(err)
	}
	declarations = [
		{ section: 2, bytes: names(props.storage_keys), entries: [] },
		{ section: 6, bytes: names(media), entries: [] },
		{ section: 10, bytes: [props.zone_days.to_u8_wrap(), props.zone_days.shr_zf_wrap(8).to_u8_wrap()], entries: [] },
		{ section: 11, bytes: names(props.session_keys), entries: [] },
		{ section: 12, bytes: names(props.env_vars), entries: [] },
	]
	declared = declarations.fold(raw, EngineHost.with_declaration)
	shared = EngineHost.with_service_check(
		declared,
		|kind, bytes| check_media_service(media, kind, bytes).map_err(format_media_check_error),
	)
	ProgramCore.Program.(
		{
			shared,
			snapshot_declarations: Environment.snapshot_declarations(props),
			workers: [],
			worker_names: [],
		},
	)
}

MediaCheckError : [InvalidPayload(Environment.MediaQueryError), UndeclaredQuery(Str)]

check_media_service : List(Str), U16, List(U8) -> Try({}, MediaCheckError)
check_media_service = |media, kind, bytes| {
	if kind == Environment.media_kind {
		query = Environment.media_query(bytes) ? |err| InvalidPayload(err)
		if !media.contains(query) {
			return Err(UndeclaredQuery(query))
		}
	}
	Ok({})
}

format_media_check_error : MediaCheckError -> Str
format_media_check_error = |err| match err {
	InvalidPayload(query_err) => Environment.format_media_query_error(query_err)
	UndeclaredQuery(query) => "media query ${Str.inspect(query)} is not declared"
}

names : List(Str) -> List(U8)
names = |declared| declared.fold(ServiceWire.put_u32([], declared.len().to_u32_wrap()), ServiceWire.put_str)

boot_facts : Boot.ProgramProps, List(U8) -> Boot.Facts
boot_facts = |props, bytes| {
	facts = match Boot.read_environment(bytes, props.media) {
		Ok(boot) => boot
		Err(err) => crash Boot.format_environment_error(err)
	}
	match Boot.check_keys(facts, { local_keys: props.storage_keys, session_keys: props.session_keys, env_vars: props.env_vars }) {
		Ok(_) => facts
		Err(err) => crash Boot.format_key_check_error(err)
	}
}

## The platform declares storage, media and time-zone facts before the engine startup profile.
expect {
	program = ProgramCore.program_boot(
		{ storage_keys: ["state"], media: ["(color)"], zone_days: 10, session_keys: ["draft"], env_vars: ["APP_FLAG"] },
		|_| Shared.text(""),
	)
	bytes = (ProgramCore.driver(program).keys)()
	var $at = 0.U64
	var $sections = []
	while $at < bytes.len() {
		tag = bytes.get($at)?
		len = (ServiceWire.get_u32(bytes, $at + 1)?).to_u64()
		body = bytes.sublist({ start: $at + 5, len })
		$sections = $sections.append((tag, body))
		$at = $at + 5 + len
	}
	$sections == [(2, names(["state"])), (6, names(["(color)"])), (10, [10, 0]), (11, names(["draft"])), (12, names(["APP_FLAG"])), (14, [0])]
}

## Through the driver a non-final interval tick updates the view and keeps the request live.
expect {
	program = ProgramCore.program(
		|| Shared.state(
			"waiting",
			|status| Shared.element(
				"main",
				[],
				[
					Shared.text_s(status.signal()),
					Shared.watch_latest(
						Shared.const({}),
						|_| [HostEffects.interval(47)],
						status.on_result(
							|_, _, outcome| match outcome {
								Ok(ms) => "tick ${ms.to_str()}"
								Err(_) => "clock error"
							},
						),
					),
				],
			),
		),
	)
	driver = ProgramCore.driver(program)
	(initial, issued, _) = (driver.init)([])
	tick = |ms| ServiceWire.put_i64([32, 0, 5, 0, 0, 0, 0, 0, 8, 0, 0, 0], ms)
	(first, update_one, _) = (driver.event)(initial, [], [], U32.highest, 1, tick(100))
	(last, update_two, _) = (driver.event)(first, [], [], U32.highest, 1, tick(147))
	issued.take_last(23) == [32, 1, 0, 0, 0, 4, 0, 0, 0, 0, 0, 0, 0, 0, 0, 4, 0, 0, 0, 47, 0, 0, 0]
		and update_one.take_last(8) == "tick 100".to_utf8()
		and update_two.take_last(8) == "tick 147".to_utf8()
		and (driver.live)(last) == [1]
}

## A subscription delivers each non-final frame through its ordinary reader.
expect {
	query = "(prefers-color-scheme: dark)"
	program = ProgramCore.program_boot(
		{ media: [query] },
		|_| Shared.state(
			"waiting",
			|status| Shared.element(
				"main",
				[],
				[
					Shared.text_s(status.signal()),
					Shared.watch_latest(
						Shared.const({}),
						|_| [HostEffects.media_changes(query)],
						status.on_result(
							|_, _, result| match result {
								Ok(Bool.True) => "dark"
								Ok(Bool.False) => "light"
								Err(_) => "refused"
							},
						),
					),
				],
			),
		),
	)
	driver = ProgramCore.driver(program)
	(initial, _, _) = (driver.init)([])
	media = |flag| [32.U8, 0, 22, 0, 0, 0, 0, 0, 1, 0, 0, 0, flag]
	(first, dark, _) = (driver.event)(initial, [], [], U32.highest, 1, media(1))
	(last, light, _) = (driver.event)(first, [], [], U32.highest, 1, media(0))
	dark.take_last(4) == "dark".to_utf8()
		and light.take_last(5) == "light".to_utf8()
		and (driver.live)(last) == [1]
}

## An environment answer reads the same whether it has a turn of its own, comes
## with resources or shares a turn. Each path has to add the declarations first.
expect {
	program = ProgramCore.program_boot(
		{ media: ["(color)"], storage_keys: ["theme"], session_keys: ["draft"] },
		|_| Shared.state(
			"waiting",
			|status| Shared.element(
				"main",
				[],
				[
					Shared.text_s(status.signal()),
					Shared.watch_latest(
						Shared.const({}),
						|_| [HostEffects.environment({})],
						status.on_result(
							|_, _, result| match result {
								Ok(fresh) => fresh.storage.fold("", |text, (key, value)| "${text}${key}=${value}")
								Err(_) => "refused"
							},
						),
					),
				],
			),
		),
	)
	facts : Boot.Facts
	facts = { url: "/", now_ms: 1, seed: 2, media: [("(color)", True)], storage: [("theme", "dark")], session: [] }
	body = Boot.write_snapshot(facts)
	answer = ServiceWire.put_u32([32, 1, 31, 0, 0, 0, 0, 0], body.len().to_u32_wrap()).concat(body)
	driver = ProgramCore.driver(program)
	mounted = || {
		(state, _, _) = (driver.init)([])
		state
	}
	(_, alone, _) = ProgramCore.deliver_event(program, mounted(), [], [], U32.highest, 1, answer)
	(_, with_handles, _) = ProgramCore.deliver_handles(program, mounted(), [], [], U32.highest, 1, answer, [])
	(_, shared, _) = EngineHost.settle_answers(ProgramCore.collect_answer(program, mounted(), 1, answer, []), [], [])
	[alone, with_handles, shared].map(|batch| batch.take_last(10)) == List.repeat("theme=dark".to_utf8(), 3)
}
