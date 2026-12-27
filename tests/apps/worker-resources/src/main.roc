app [grants, main] { pf: platform "../../../../platform/main.roc" }

import pf.Engine
import pf.Grants
import pf.Ui
import pf.Worker

grants = Grants.use([Grants.workers])

## Count words off the main thread through the three resource entry points.
main : Engine.Program
main = Engine.program(|| Engine.state("", view)).with_workers([count.registration()])

## The same task is shared by independent resource sites.
count : Worker.Task(Str, U64, Worker.Never)
count = Worker.task({
	name: "roc-native-macos.fixture/workers/count",
	run!: |text| {
		if text == "internal:" {
			crash "internal: deliberate worker fixture failure"
		}
		Ok(text.split_on(" ").count_if(|word| !word.is_empty()))
	},
})

view : Engine.State(Engine.In(Engine.Root, Str), Str) -> Engine.Elem(Engine.In(Engine.Root, Str))
view = |cell| {
	input = cell.signal()
	Ui.vstack(
		{ padding: All(16), align: Fill },
		[
			Ui.text_field(input, { label: "Words", on_input: cell.set_value(|_, text| text), placeholder: "Words" }),
			Worker.resource(count, input, |remote|
				Ui.text(remote.map(|result| "Always: ${(result.answered() ?? 0).to_str()}"), {})),
			Worker.resource_when(count, input.map(|text| if (text.is_empty()) Skip else Run(text)), |remote|
				Ui.text(remote.map(|result| when_status(Worker.status(result))), {})),
			Worker.gather(count, input.map(|text| [text, "two words"]), |gathered|
				Ui.text(gathered.map(|result| "Gathered: ${Str.join_with((result.all.answered() ?? []).map(U64.to_str), ", ")}"), {})),
		],
	)
}

## A conditional resource distinguishes skipping from completing a job.
when_status : Worker.Status(U64, Worker.Never) -> Str
when_status = |status| match status {
	Unasked => "Conditional: skipped"
	Working => "Conditional: working"
	Answered(n) => "Conditional: ${n.to_str()}"
	Lost(Internal) => "Conditional: internal fault"
	_ => "Conditional: failed"
}
