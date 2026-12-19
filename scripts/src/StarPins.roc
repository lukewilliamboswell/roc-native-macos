import Facade
import Release

## Check the same headers that roc uses to resolve suite dependencies.
StarPins := [].{
	source : Str -> Str
	source = |text| Str.join_with(text.split_on("\n").drop_if(|line| line.trim().starts_with("#")), "\n")

	same_engine : Str, Str -> Bool
	same_engine = |main_source, root|
		match Facade.package_url(StarPins.source(main_source)) {
			Ok(url) => Facade.package_url(StarPins.source(root)) == Ok(url)
			Err(_) => Bool.False
		}

	## The dev environment lists its bundles as quoted URLs. Ignore program
	## downloads and comments outside the package lists.
	pinned : Str -> Try(Str, [MissingOrAmbiguous])
	pinned = |blueprint| {
		var $stars = []
		for block in StarPins.source(blueprint).split_on("RocPackages([").drop_first(1) {
			entries = block.split_on("])").first() ?? ""
			for value in entries.split_on("\"") {
				if value.starts_with("https://github.com/lukewilliamboswell/roc-star/releases/download/") and value.ends_with(".tar.zst") {
					$stars = $stars.append(value)
				}
			}
		}
		match $stars {
			[url] => Ok(url)
			_ => Err(MissingOrAmbiguous)
		}
	}

	suite : Str -> Bool
	suite = |path|
		match path.split_on("/") {
			["tests", "star", _, name] | ["examples", _, "tests", "star", name] => name == "correctness.roc" or name == "perf.roc"
			_ => Bool.False
		}

	matches : Str, Str -> Bool
	matches = |text, url| Release.platform_of(StarPins.source(text)) == Ok(url)
}

## A missing engine on both sides is never agreement.
expect {
	a = "packages { engine: \"https://x/A.tar.zst\" }"
	b = "package [Ui] { engine: \"https://x/B.tar.zst\" }"
	StarPins.same_engine(a, a) and !StarPins.same_engine(a, b) and !StarPins.same_engine("", "")
}

## Only the pinned platform in the actual app header counts.
expect {
	url = "https://github.com/lukewilliamboswell/roc-star/releases/download/example/A.tar.zst"
	pin = "RocPackages([\"${url}\"])"
	StarPins.pinned(pin) == Ok(url) and StarPins.pinned("${pin}\n${pin}") == Err(MissingOrAmbiguous)
		and StarPins.pinned("# ${pin}\nRocPackages([])") == Err(MissingOrAmbiguous)
		and StarPins.matches("app [target] { star: platform \"${url}\" }", url)
		and !StarPins.matches("# star: platform \"${url}\"\napp [target] { star: platform \"old\" }", url)
}

## Check even a new family's suites before it is added to the runner.
expect StarPins.suite("tests/star/future/correctness.roc") and StarPins.suite("examples/music/tests/star/perf.roc") and !StarPins.suite("tests/star/host/Hosted.roc")
