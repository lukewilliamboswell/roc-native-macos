#!/usr/bin/env roc-stable
app [main!] {
	cli: platform "https://github.com/roc-lang/basic-cli/releases/download/0.28.1/7brgwR8YUqfeGrkdfF1V4GPPN7DnP7ftqub9KcrTEZtr.tar.zst",
	roc: "0.1.0",
}

import cli.OsStr
import cli.Stderr
import cli.Stdout
import src/BuildProfile

## Print a build profile's compiler flags on one line, for a shell harness
## that builds a program without the app tool:
##
##     roc-stable scripts/build_flags.roc -- speed
main! : List(OsStr) => Try({}, _)
main! = |raw| {
	args = raw.map(OsStr.display).drop_if(|arg| arg == "--")
	match [Dev, Size, Speed].find_first(|profile| [BuildProfile.name(profile)] == args) {
		Ok(profile) => Stdout.line!(Str.join_with(BuildProfile.flags(profile), " "))
		Err(_) => {
			Stderr.line!("Usage: roc-stable scripts/build_flags.roc -- dev|size|speed")?
			Err(Exit(2))
		}
	}
}
