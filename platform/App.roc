import Engine
import ProgramCore
import ServiceWire

## Commands for the running macOS app.
App := [].{

	## Request termination as Command-Q does. A leave guard can hold it.
	quit : () -> Engine.Command
	quit = || ServiceWire.app_command(232)

	## Finish a held quit or quit immediately, regardless of a leave guard.
	quit_now : () -> Engine.Command
	quit_now = || ServiceWire.app_command(233)

	## Cancel a held quit. This has no effect when there is no pending quit.
	cancel_quit : () -> Engine.Command
	cancel_quit = || ServiceWire.app_command(231)
}

## Each lifecycle command carries its own kind, an empty handle list and an empty body.
expect {
	[(App.cancel_quit(), 231.U8), (App.quit(), 232), (App.quit_now(), 233)]
		.all(
			|(command, kind)| {
				view = || Engine.watch(Engine.const({}), |_| [Engine.command(command)], Engine.ignore({}))
				(_, batch, _) = (ProgramCore.driver(Engine.program(view)).init)([])
				frame = [33, kind, 0, 0, 0, 0, 0, 0, 0, 0, 0]
				var $at = 0
				while $at < batch.len() {
					if batch.sublist({ start: $at, len: frame.len() }) == frame {
						return Bool.True
					}
					$at = $at + 1
				}
				Bool.False
			},
		)
}
