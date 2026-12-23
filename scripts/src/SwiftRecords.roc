import cli.Path
import Files
import HostModules

## What lets the Swift driver compile only what a change reaches.
SwiftRecords := [].{

	## What a module compiles with beside its Swift sources: headers, and facts
	## such as the compiler's version.
	Inputs : { headers : List(Str), facts : List(Str) }

	## The driver follows changes to a module's Swift sources, also when one
	## comes or goes, and to the modules that it imports. Start the records of
	## one module again when anything else that it compiles with changes: the
	## compiler, its options, a header or the checkout's path. The other modules
	## keep theirs.
	keep! : Str, List({ group : HostModules.Group, args : List(Str) }), Inputs => Try({}, Str)
	keep! = |objects, compiles, { headers, facts }| {
		digests = Files.digests!(headers)?
		read = facts.concat(headers.map(|path| "${digests.get(path) ?? "missing"}  ${path}"))
		for { group, args } in compiles {
			options = args.drop_if(|arg| group.sources.any(|source| arg.ends_with(source)))
			text = Str.join_with(read.concat(options), "\n")
			key = "${objects}/${group.name}.txt"
			dir = "${objects}/${group.name}"
			for path in HostModules.directories(objects, [group]) {
				Path.create_all!(Path.utf8(path)) ? |_| "Could not create ${path}."
			}
			if (Path.read_utf8!(Path.utf8(key)) ?? "") != text {
				# A stop from here on leaves no key, and the next build starts again.
				Path.write_utf8!(Path.utf8(key), "") ? |_| "Could not write ${key}."
				Path.delete_all!(Path.utf8(dir)) ? |_| "Could not clear ${dir}."
				Path.create_all!(Path.utf8(dir)) ? |_| "Could not create ${dir}."
				Path.write_utf8!(Path.utf8(key), text) ? |_| "Could not write ${key}."
			}
			# The driver leaves what it made from a source that is gone.
			entries = Path.list!(Path.utf8(dir)) ? |_| "Could not list ${dir}."
			for entry in entries {
				if SwiftRecords.is_left_over(group, entry.display()) {
					Path.delete!(entry) ? |_| "Could not delete ${entry.display()}."
				}
			}
		}
		Ok({})
	}

	## Whether a file is the output of a source that the module does not have.
	is_left_over : HostModules.Group, Str -> Bool
	is_left_over = |group, path| {
		name = path.split_on("/").last() ?? path
		[".o", ".swiftdeps", ".d"].any(
			|suffix| {
				source = "/${name.drop_suffix(suffix)}.swift"
				name.ends_with(suffix) and name != "module.swiftdeps" and !group.sources.any(|path_of| path_of.ends_with(source))
			},
		)
	}
}

expect {
	left_over = |name| SwiftRecords.is_left_over({ name: "A", sees: [], sources: ["host/app/B.swift", "host/app/CaptureProbe.swift"] }, "out/A/${name}")
	left_over("Gone.o") and left_over("Gone.swiftdeps") and left_over("Gone.d") and left_over("Probe.o")
		and !left_over("B.o") and !left_over("B.swiftdeps") and !left_over("module.swiftdeps") and !left_over("module.priors")
}
