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

	# TODO(slow-lambda-sets)
	# TODO(specialized-crashes)
	## The compiler flags for one profile.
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
