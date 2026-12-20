import cli.Cmd
import cli.Path
import cli.Random

## Publish complete development bundles under the caller's session lock.
DevBundle := [].{
	directory! : Path.Path => Try({}, _)
	directory! = |path| match Path.type!(path) {
		Ok(IsDir) => Ok({})
		Ok(_) => Err(DevBundleUnmanaged(path.display()))
		Err(PathErr(NotFound, _)) => Path.create_dir!(path)
		Err(problem) => Err(problem)
	}

	## Discard the caller's private tree, including copied read-only asset
	## directories. Inspect directories without following links.
	discard! : Path.Path => Try({}, _)
	discard! = |path| match Path.type!(path) {
		Err(PathErr(NotFound, _)) => Ok({})
		Ok(IsDir) => {
			writable_directories!(path)?
			Path.delete_all!(path)
		}
		Ok(_) => Err(DevBundleUnmanaged(path.display()))
		Err(problem) => Err(problem)
	}

	publish! : Str, Str, Str => Try(Str, _)
	publish! = |directory, stage_dir, bundle| {
		dev = Path.utf8(directory)
		public = dev.join(bundle)
		relative = ".generations/${bundle}"
		top = dev.join(".generations")
		generations = dev.join(relative)
		DevBundle.directory!(top)?
		DevBundle.directory!(generations)?
		current = current_generation!(public, top, generations, bundle)?
		stage = Path.utf8(stage_dir)
		# Keep the current generation through the swap. A reader already
		# resolving the old link can still open the old bundle.
		retired = stage.join("retired")
		DevBundle.discard!(retired)?
		for entry in Path.list!(generations)? {
			name = (Path.filename(entry).map_ok(Path.to_str) ?? Ok("")) ?? ""
			if name != (current ?? "") and owned!(entry, name, bundle)? {
				Path.rename!(entry, retired)?
				DevBundle.discard!(retired)?
			}
		}
		next = Random.seed_u64!()?.to_str()
		generation = generations.join(next)
		match Path.type!(generation) {
			Err(PathErr(NotFound, _)) => {}
			Err(problem) => return Err(problem)
			Ok(_) => return Err(DevBundleUnmanaged(generation.display()))
		}
		staged = stage.join("generation")
		Path.write_utf8!(staged.join(marker), "roc-native-macos dev ${next}\n")?
		temporary_link = stage.join("publish")
		match Path.type!(temporary_link) {
			Ok(IsSymLink) => Path.delete!(temporary_link)?
			Err(PathErr(NotFound, _)) => {}
			Err(problem) => return Err(problem)
			Ok(_) => return Err(DevBundleUnmanaged(temporary_link.display()))
		}
		Path.symlink!(Path.utf8("${relative}/${next}/${bundle}"), temporary_link, Directory)?
		Path.rename!(staged, generation)?
		# Recheck after preparing the new generation to catch a path that the
		# user moved or replaced during the build.
		if current_generation!(public, top, generations, bundle)? != current {
			return Err(DevBundleUnmanaged(public.display()))
		}
		# A single rename replaces the link without moving the live bundle
		# away from the public name first.
		Path.rename!(temporary_link, public)?
		Ok(generation.join(bundle).display())
	}
}

marker = ".macos-dev-generation"

current_generation! : Path.Path, Path.Path, Path.Path, Str => Try(Try(Str, [Unpublished]), _)
current_generation! = |public, top, generations, bundle| {
	match Path.type!(public) {
		Err(PathErr(NotFound, _)) => return Ok(Err(Unpublished))
		Ok(IsSymLink) => {}
		Ok(_) => return Err(DevBundleUnmanaged(public.display()))
		Err(problem) => return Err(problem)
	}
	link = Path.to_str(Path.read_link!(public)?) ? |_| DevBundleUnmanaged(public.display())
	match link.split_on("/") {
		[".generations", stored, nonce, leaf] if stored == leaf and stored.ends_with(".app") => {
			# Only the filesystem can tell whether two spellings name the
			# same directory, including case and Unicode equivalence.
			if (stored != bundle and !same_directory!(top.join(stored), generations)?)
				or !owned!(generations.join(nonce), nonce, leaf)? {
				return Err(DevBundleUnmanaged(public.display()))
			}
			Ok(Ok(nonce))
		}
		_ => Err(DevBundleUnmanaged(public.display()))
	}
}

same_directory! : Path.Path, Path.Path => Try(Bool, _)
same_directory! = |stored, current| {
	if Path.type!(stored) != Ok(IsDir) {
		return Ok(Bool.False)
	}
	result = Cmd.new("/bin/test").args([stored.to_os_str(), "-ef", current.to_os_str()]).run!()?
	Ok(result.status == Exited(0))
}

is_nonce : Str -> Bool
is_nonce = |nonce|
	match U64.from_str(nonce) {
		Ok(value) => value.to_str() == nonce
		Err(_) => Bool.False
	}

owned! : Path.Path, Str, Str => Try(Bool, _)
owned! = |directory, nonce, bundle| {
	if !is_nonce(nonce) or Path.type!(directory) != Ok(IsDir) {
		return Ok(Bool.False)
	}
	stamp = directory.join(marker)
	if Path.type!(stamp) != Ok(IsFile) or Path.read_utf8!(stamp) != Ok("roc-native-macos dev ${nonce}\n") {
		return Ok(Bool.False)
	}
	# A marker plus the real app must be the only direct entries before
	# the tool takes ownership of the whole generation for removal.
	app_path = directory.join(bundle)
	children = Path.list!(directory)?
	Ok(Path.type!(app_path) == Ok(IsDir) and children.len() == 2)
}

writable_directories! : Path.Path => Try({}, _)
writable_directories! = |root| {
	if !(Path.is_writable!(root)?) {
		result = Cmd.new("/bin/chmod").args(["-h", "u+w", Path.to_os_str(root)]).run!()?
		if result.status != Exited(0) {
			return Err(DevBundleCleanup(root.display()))
		}
	}
	for entry in Path.list!(root)? {
		if Path.type!(entry)? == IsDir {
			writable_directories!(entry)?
		}
	}
	Ok({})
}
