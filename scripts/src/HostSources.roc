import cli.Path
import Build

HostSources := [].{

	## Discover Swift files under a checkout-relative directory, sorted by path.
	## The excluded directory paths are checked for symlinks before being skipped.
	collect! : Str, List(Str) => Try(List(Str), Str)
	collect! = |root, skipped| {
		directory = Path.utf8(root)
		if kind!(directory)? != IsDir {
			return Err("Swift source root ${Str.inspect(root)} must be a directory.")
		}
		walk!(directory, skipped.map(Path.utf8), []).map_ok(|sources| sources.sort_with(Build.compare))
	}

	walk! : Path.Path, List(Path.Path), List(Str) => Try(List(Str), Str)
	walk! = |directory, skipped, sources| {
		entries = Path.list!(directory) ? |_| "Could not list Swift source directory ${Str.inspect(directory.display())}."
		var $sources = sources
		for entry in entries {
			match kind!(entry)? {
				IsDir if !skipped.contains(entry) => {
					$sources = walk!(entry, skipped, $sources)?
				}
				IsFile => {
					path = entry.display()
					if path.ends_with(".swift") {
						if entry != Path.utf8(path) {
							return Err("Swift source ${Str.inspect(entry)} needs a UTF-8 path.")
						}
						$sources = $sources.append(path)
					}
				}
				_ => {}
			}
		}
		Ok($sources)
	}

	## Inspect each entry without following links, including broken links.
	kind! : Path.Path => Try([IsDir, IsFile, IsOther], Str)
	kind! = |path| {
		kind = Path.type!(path) ? |_| "Could not inspect Swift source tree entry ${Str.inspect(path.display())}."
		match kind {
			IsSymLink => Err("Symbolic link ${Str.inspect(path.display())} is not allowed in the host Swift source tree.")
			IsDir => Ok(IsDir)
			IsFile => Ok(IsFile)
			IsOther => Ok(IsOther)
		}
	}
}
