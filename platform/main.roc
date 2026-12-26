# TODO(fmt-requires)

## Native macOS platform driven through the roc-signals engine.
## The Swift host applies its command stream to AppKit views and passes
## events back to Roc. The platform supplies the services and native UI.
platform ""
	requires {
		[Store : st] for grants : Grants.Config,
		main : Engine.Program(Store)
	}
	exposes [App, Audio, Charts, Clipboard, Cmd, Engine, Files, Format, Grants, Layout, Notifications, Print, RowSet, Sqlite, System, SystemFacts, Tcp, Ui, Wire, Worker, Workspace]
	packages { engine: "https://github.com/lukewilliamboswell/roc-signals/releases/download/0.11.0/engine-8VU7TTHm1Q4G4MsnVS2ZKHidEghvXSqzPVj4VHMB8gCC.tar.zst", time: "https://github.com/lukewilliamboswell/roc-time/releases/download/0.6.1/roc-time-BXJSgpnY5WHHL3ww6LnqE4M8K3uYU8p9G5bvvn2pdQAb.tar.zst" }
	provides {
		"roc_engine_ask": ask_for_host!,
		"roc_engine_collect": collect_for_host,
		"roc_engine_drop": drop_for_host,
		"roc_engine_event": event_for_host,
		"roc_engine_forget": forget_for_host,
		"roc_engine_grants": grants_for_host,
		"roc_engine_handles": handles_for_host,
		"roc_engine_init": init_for_host,
		"roc_engine_keys": keys_for_host,
		"roc_engine_prepare": prepare_for_host!,
		"roc_engine_register_grants": register_grants_for_host!,
		"roc_engine_settle": settle_for_host,
		"roc_engine_version": version_for_host,
		"roc_engine_work": work_for_host!,
	}
	hosted {
		"roc_cmd_boxed": CmdHost.boxed!,
		"roc_cmd_close_input": CmdHost.close_input!,
		"roc_cmd_kill": CmdHost.kill!,
		"roc_cmd_spawn": CmdHost.spawn!,
		"roc_folder_boxed": FolderHost.boxed!,
		"roc_grant_register_audio": Hosted.register_audio!,
		"roc_grant_register_cmd": Hosted.register_cmd!,
		"roc_grant_register_http": Hosted.register_http!,
		"roc_grant_register_notifications": Hosted.register_notifications!,
		"roc_grant_register_sqlite": Hosted.register_sqlite!,
		"roc_grant_register_tcp": Hosted.register_tcp!,
		"roc_grant_register_workers": Hosted.register_workers!,
		"roc_job_clock_monotonic": JobInputHost.clock_monotonic!,
		"roc_job_clock_now": JobInputHost.clock_now!,
		"roc_job_random_bytes": JobInputHost.random_bytes!,
		"roc_progress_report": ProgressHost.report!,
		"roc_sqlite_boxed": SqliteHost.boxed!,
		"roc_sqlite_open": SqliteHost.open!,
		"roc_sqlite_run": SqliteHost.run!,
		"roc_stream_emit": StreamHost.emit!,
		"roc_task_answer_stored": Hosted.answer_stored!,
		"roc_task_append": Hosted.append!,
		"roc_task_append_file": Hosted.append_file!,
		"roc_task_asset": Hosted.asset!,
		"roc_task_digest": Hosted.digest!,
		"roc_task_finish": Hosted.finish!,
		"roc_task_mime": Hosted.mime!,
		"roc_task_mint": Hosted.mint!,
		"roc_task_open": Hosted.open!,
		"roc_task_read": Hosted.read!,
		"roc_task_read_bytes": Hosted.read_bytes!,
		"roc_task_remove_stored": Hosted.remove_stored!,
		"roc_task_size": Hosted.size!,
		"roc_task_store": Hosted.store!,
		"roc_task_stored": Hosted.stored!,
		"roc_tcp_boxed": TcpHost.boxed!,
		"roc_tcp_close": TcpHost.close!,
		"roc_wait_cmd_line": CmdHost.line!,
		"roc_wait_cmd_output": CmdHost.output!,
		"roc_wait_cmd_read": CmdHost.read!,
		"roc_wait_cmd_wait": CmdHost.wait!,
		"roc_wait_cmd_write": CmdHost.write!,
		"roc_wait_folder_entries": FolderHost.entries!,
		"roc_wait_folder_more": FolderHost.more!,
		"roc_wait_folder_open": FolderHost.open!,
		"roc_wait_look_again": WaitHost.look_again!,
		"roc_wait_read": WaitHost.read!,
		"roc_wait_sleep": WaitHost.sleep!,
		"roc_wait_stored": WaitHost.stored!,
		"roc_wait_tcp_connect": TcpHost.connect!,
		"roc_wait_tcp_line": TcpHost.line!,
		"roc_wait_tcp_read": TcpHost.read!,
		"roc_wait_tcp_write": TcpHost.write!,
	}
	targets: {
		inputs_dir: "targets/",
		arm64mac: { inputs: ["libhost.a", app] },
		x64mac: { inputs: ["libhost.a", app] },
		x64v1mac: { inputs: ["libhost.a", app] },
	}

import engine.EngineHost
import App
import Audio
import Charts
import Clipboard
import Effects
import Engine
import Files
import Format
import FolderHost
import GrantHost
import Grants
import Hosted
import JobInputHost
import Layout
import Notifications
import Print
import ProgramCore
import ProgressHost
import RowSet
import Sqlite
import SqliteHost
import StreamHost
import System
import SystemFacts
import Cmd
import CmdHost
import Tcp
import TcpHost
import Ui
import WaitHost
import Wire
import Worker
import Workspace
import WorkerRuntime

## One host call's result: the state (owned by the host until the next call),
## this turn's command bytes and the instance's work record (both owned
## by the host and passed back into the next call for reuse).
Step : { cmds : List(U8), state : Handle, work : List(U8) }

## The opaque engine state the host passes back to Roc without reading it.
Handle : Box(EngineHost.App(Store))

## The wire protocol version the engine speaks (Appendix B of
## https://github.com/lukewilliamboswell/roc-signals/blob/0.11.0/design.md).
version_for_host : () -> U32
version_for_host = || ProgramCore.driver(main).version

## Declarations the host reads before mount: local and session storage keys,
## media queries, time-zone span, environment variable names and the startup profile.
keys_for_host : () -> List(U8)
keys_for_host = || {
	declarations = (ProgramCore.driver(main).keys)()
	# A worker catalogue is a property of the program. Its empty marker
	# makes a missing grant observable before the first job is requested.
	if (ProgramCore.workers(main).is_empty()) declarations else declarations.concat([15, 0, 0, 0, 0])
}

## Parse the authority before evaluating the program or registering services.
grants_for_host : () -> List(U8)
grants_for_host = || match GrantHost.seal(grants) {
	Ok(bytes) => [0].concat(bytes)
	Err(problem) => [1].concat(GrantHost.explain(problem).to_utf8())
}

## Register the services named by a configuration the host has sealed.
register_grants_for_host! : () => {}
register_grants_for_host! = || GrantHost.register!(grants)

## Mount with the boot bytes the host read for those declarations.
init_for_host : List(U8) -> Step
init_for_host = |boot| {
	(state, cmds, work) = (ProgramCore.driver(main).init)(boot)
	{ cmds, state: Box.box(state), work }
}

## Route an event (node id, handler number, payload bytes) through one
## turn, reusing the previous call's command and work buffers.
event_for_host : Handle, List(U8), List(U8), U32, U32, List(U8) -> Step
event_for_host = |boxed, buf, wbuf, node, handler, payload| {
	(next, cmds, work) = EngineHost.deliver_event(Box.unbox(boxed), buf, wbuf, node, handler, payload)
	{ cmds, state: Box.box(next), work }
}

## Route an event that brings handles through one turn. The staged handles
## move into the engine with the call.
handles_for_host : Handle, List(U8), List(U8), U32, U32, List(U8), List(Box(U64)) -> Step
handles_for_host = |boxed, buf, wbuf, node, handler, record, blobs| {
	(next, cmds, work) = EngineHost.deliver_handles(Box.unbox(boxed), buf, wbuf, node, handler, record, blobs)
	{ cmds, state: Box.box(next), work }
}

## Run the handler of the answer to request `id` in a turn that it shares with the
## answers before it and after it. The staged handles move into the engine with
## the call. The host calls `settle_for_host` before any other entry.
collect_for_host : Handle, U64, List(U8), List(Box(U64)) -> Handle
collect_for_host = |boxed, id, record, handles| Box.box(ProgramCore.collect_answer(main, Box.unbox(boxed), { id, record, handles }))

## End the shared turn: refresh what its answers wrote, once, and hand over
## their commands as one batch.
settle_for_host : Handle, List(U8), List(U8) -> Step
settle_for_host = |boxed, buf, wbuf| {
	(next, cmds, work) = EngineHost.settle_answers(Box.unbox(boxed), buf, wbuf)
	{ cmds, state: Box.box(next), work }
}

## A worker instance's job
## (see `docs/architecture-services.adoc#workers`): run the task named in the payload
## (`name:str input:rest`) with the handles the host minted for the job's
## files, which move into Roc with the call, and return its answer,
## `n:u32 (token:u64)* output:rest`. The engine gets the platform's hosted
## effects with the call (`Effects.job`), and the job's files and builders
## carry them. A worker instance never mounts.
work_for_host! : List(U8), List(Box(U64)) => List(U8)
work_for_host! = |payload, handles| WorkerRuntime.work!(ProgramCore.workers(main), Effects.job, payload, handles)

## A worker instance's preparation (see `docs/architecture-services.adoc#workers`): run the preparation named in
## `prep:str init:rest` with the handles of its files and return the state
## the instance keeps, which the host owns until a job runs a task on it or
## the instance forgets it, and whether it is only the preparation's error.
prepare_for_host! : List(U8), List(Box(U64)) => { failed : Bool, held : Box(WorkerRuntime.Kept) }
prepare_for_host! = |payload, handles| {
	kept = WorkerRuntime.work_prepare!(ProgramCore.workers(main), Effects.job, payload, handles)
	{ failed: kept.failed(), held: Box.box(kept) }
}

## A job of a preparation's task
## on the held state; the state moves in and back out with the job's answer.
ask_for_host! : Box(WorkerRuntime.Kept), List(U8), List(Box(U64)) => { held : Box(WorkerRuntime.Kept), out : List(U8) }
ask_for_host! = |boxed, payload, handles| {
	state = Box.unbox(boxed)
	out = WorkerRuntime.work_ask!(state, payload, handles)
	{ held: Box.box(state), out }
}

## Let go of the held state: the instance evicts it or prepares another.
forget_for_host : Box(WorkerRuntime.Kept) -> {}
forget_for_host = |_boxed| {}

## Teardown: the state and both buffers are released with the call.
drop_for_host : Handle, List(U8), List(U8) -> {}
drop_for_host = |_boxed, _buf, _wbuf| {}
