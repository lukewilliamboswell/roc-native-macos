import FileInternal
import Hosted

## The file operations the worker runtime, files and builders use.
## This record wraps the hosted calls so their users can carry the effects
## as values and tests can provide pure implementations.
##
## Not exposed to apps. Each effect is a lambda that calls the hosted
## function, so no bare hosted function is stored as a value.
Effects := [].{

	## The synchronous worker effects served by the macOS host.
	job : FileInternal.JobEffects
	job = {
		read!: |token, start, len| Hosted.read!(token, start, len),
		size!: |token| Hosted.size!(token),
		mint!: || Hosted.mint!(),
		open!: |token, name, mime, from, start, len| Hosted.open!(token, name, mime, from, start, len),
		append!: |token, bytes| Hosted.append!(token, bytes),
		append_file!: |token, file, start, len| Hosted.append_file!(token, file, start, len),
		finish!: |token, file| Hosted.finish!(token, file),
	}
}
