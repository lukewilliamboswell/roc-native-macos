## The released launcher's entry point, with the tool package from this checkout.
app [main!] {
	cli: platform "https://github.com/roc-lang/basic-cli/releases/download/0.28.1/7brgwR8YUqfeGrkdfF1V4GPPN7DnP7ftqub9KcrTEZtr.tar.zst",
	tool: "../../cli/main.roc",
}

import tool.MacOS

main! = |args| MacOS.run!(args)
