import cli.Path
import Files
import HostModules

## What lets the Swift driver compile only what a change reaches.
SwiftRecords := [].{

	## What a module compiles with beside its Swift sources: headers, and facts
	## such as the compiler's version.
	Inputs : { headers : List(Str), facts : List(Str) }

	## The driver follows changes to a module's Swift sources and to the modules
	## that it imports. Start the records of one module again when anything else
	## that it compiles with changes: the compiler, its options, its list of
	## files, a header or the checkout's path. The other modules keep theirs.
	keep! : Str, List({ group : HostModules.Group, args : List(Str) }), Inputs => Try({}, Str)
	keep! = |objects, compiles, { headers, facts }| {
		digests = Files.digests!(headers)?
		read = facts.concat(headers.map(|path| "${digests.get(path) ?? "missing"}  ${path}"))
		for { group, args } in compiles {
			text = Str.join_with(read.concat(args), "\n")
			key = "${objects}/${group.name}.txt"
			dir = "${objects}/${group.name}"
			for path in HostModules.directories(objects, [group]) {
				Path.create_all!(Path.utf8(path)) ? |_| "Could not create ${path}."
			}
			if (Path.read_utf8!(Path.utf8(key)) ?? "") != text {
				Path.delete_all!(Path.utf8(dir)) ? |_| "Could not clear ${dir}."
				Path.create_all!(Path.utf8(dir)) ? |_| "Could not create ${dir}."
				Path.write_utf8!(Path.utf8(key), text) ? |_| "Could not write ${key}."
			}
		}
		Ok({})
	}
}
