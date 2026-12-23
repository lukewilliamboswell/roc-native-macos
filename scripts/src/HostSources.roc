import cli.Path
import Build

HostSources := [].{

	## Discover Swift files under a checkout-relative directory, sorted by path.
	## The excluded directory paths are checked for symlinks before being skipped.
	collect! : Str, List(Str) => Try(List(Str), Str)
	collect! = |root, skipped| collect_files!(root, skipped, ".swift")

	## Zig's build recipe and dependency manifest belong in the fingerprint
	## alongside the sources, headers and tests.
	zig! : () => Try(List(Str), Str)
	zig! = || collect_files!("host/zig", ["host/zig/.zig-cache", "host/zig/zig-out", "host/zig/zig-pkg"], "")

	## The module map of the host, and every header of the repository that it
	## reaches.
	headers! : () => Try(List(Str), Str)
	headers! = || {
		var $found = []
		var $rest = ["host/module.modulemap"]
		while !$rest.is_empty() {
			path = $rest.first() ?? ""
			text = Path.read_utf8!(Path.utf8(path)) ? |_| "Could not read ${path}, which a header of the host names."
			$found = $found.append(path)
			$rest = $rest.drop_first(1).concat(Build.included(path, text)).drop_if(|next| $found.contains(next))
		}
		Ok($found.sort_with(Build.compare))
	}

	collect_files! : Str, List(Str), Str => Try(List(Str), Str)
	collect_files! = |root, skipped, suffix| {
		directory = Path.utf8(root)
		if kind!(directory)? != IsDir {
			return Err("Host source root ${Str.inspect(root)} must be a directory.")
		}
		walk!(directory, skipped.map(Path.utf8), suffix, []).map_ok(|sources| sources.sort_with(Build.compare))
	}

	walk! : Path.Path, List(Path.Path), Str, List(Str) => Try(List(Str), Str)
	walk! = |directory, skipped, suffix, sources| {
		entries = Path.list!(directory) ? |_| "Could not list host source directory ${Str.inspect(directory.display())}."
		var $sources = sources
		for entry in entries {
			match kind!(entry)? {
				IsDir if !skipped.contains(entry) => {
					$sources = walk!(entry, skipped, suffix, $sources)?
				}
				IsFile => {
					path = entry.display()
					if path.ends_with(suffix) {
						if entry != Path.utf8(path) {
							return Err("Host source ${Str.inspect(entry)} needs a UTF-8 path.")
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
		kind = Path.type!(path) ? |_| "Could not inspect host source tree entry ${Str.inspect(path.display())}."
		match kind {
			IsSymLink => Err("Symbolic link ${Str.inspect(path.display())} is not allowed in the host source tree.")
			IsDir => Ok(IsDir)
			IsFile => Ok(IsFile)
			IsOther => Ok(IsOther)
		}
	}
}
