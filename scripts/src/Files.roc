import cli.Cmd
import cli.OsStr
import cli.Path

## List the checkout's files and take their digests.
Files := [].{

	## The SHA-256 of each file, many to one `shasum`.
	digests! : List(Str) => Try(Dict(Str, Str), Str)
	digests! = |paths| {
		var $digests = Dict.empty()
		var $rest = paths
		while !$rest.is_empty() {
			batch = $rest.take_first(500)
			$rest = $rest.drop_first(500)
			printed = Cmd.new("shasum").args(["-a", "256", "--"].concat(batch).map(OsStr.from_str)).capture!() ? |_| "Could not take the digests of ${batch.first() ?? ""} and ${(batch.len() - 1).to_str()} others."
			for line in printed.split_on("\n") {
				match line.split_first("  ") {
					Ok({ before, after }) => {
						$digests = $digests.insert(after, before)
					}
					Err(_) => {}
				}
			}
		}
		Ok($digests)
	}

	## The files git tracks, or would track, below these paths.
	sources! : List(Str) => Try(List(Str), Str)
	sources! = |paths| {
		listed = Cmd.new("git").args(["ls-files", "--cached", "--others", "--exclude-standard", "--"].concat(paths).map(OsStr.from_str)).capture!() ? |_| "Could not list the files below ${Str.join_with(paths, ", ")}."
		present!(listed.split_on("\n"))
	}

	## The SHA-256 digest of each file that exists.
	file_digests! : List(Str) => Try(Dict(Str, Str), Str)
	file_digests! = |paths| Files.digests!(present!(paths)?)

	## Every file below a directory of generated inputs, or none when it is absent.
	generated! : Str => Try(List(Str), Str)
	generated! = |dir| {
		if !(Path.is_dir!(Path.utf8(dir)) ?? Bool.False) {
			return Ok([])
		}
		listed = Cmd.new("find").args([dir, "-type", "f"].map(OsStr.from_str)).capture!() ? |_| "Could not list the files below ${dir}."
		present!(listed.split_on("\n"))
	}
}

present! : List(Str) => Try(List(Str), Str)
present! = |paths| {
	var $found = []
	for path in paths {
		if !path.is_empty() and (Path.is_file!(Path.utf8(path)) ?? Bool.False) {
			$found = $found.append(path)
		}
	}
	Ok($found)
}
