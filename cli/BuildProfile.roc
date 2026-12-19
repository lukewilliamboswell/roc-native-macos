## How Roc compiles an application.
BuildProfile := [].{
	Profile : [Dev, Size, Speed]

	## The profile's command-line name.
	name : Profile -> Str
	name = |profile|
		match profile {
			Dev => "dev"
			Size => "size"
			Speed => "speed"
		}

	## The compiler flags for one profile.
	##
	## TODO(slow-lambda-sets): Retest the N = 64 reproducer with the release
	## compiler using `--opt=speed --no-cache` and both `--specialize` settings.
	## Drop `--specialize=no` and record the speed bounds again when the two
	## builds take comparable time.
	## https://github.com/roc-lang/roc/issues/13412
	## https://github.com/roc-lang/roc/issues/13413
	flags : Profile -> List(Str)
	flags = |profile|
		match profile {
			Dev => ["--opt=dev"]
			Size => ["--opt=size"]
			Speed => ["--opt=speed", "--specialize=no"]
		}
}

## Each profile selects its compiler settings explicitly.
expect [Dev, Size, Speed].map(BuildProfile.flags) == [["--opt=dev"], ["--opt=size"], ["--opt=speed", "--specialize=no"]]
