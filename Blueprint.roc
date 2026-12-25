# Development environment and tasks for roc-native-macos, realised by roc-blueprint.
#
#     blueprint run check                  # the pull-request gate
#     blueprint run check -- --smoke       # a quick subset for work in flight
#     blueprint run build                  # Swift host, linker stubs, examples and fixture apps
#     blueprint run build -- counter       # one example, after the platform is built
#     blueprint run test                   # roc test on the platform root, examples and fixture apps
#     blueprint run example -- counter     # start one example
#     blueprint run examples               # every example's specs
#     blueprint run check -- fixtures       # every fixture app's specs
#     blueprint run examples -- --update   # record what they print now, as a reviewable diff
#     blueprint run bundle                 # the platform bundle, in build/platform/<hash>.tar.zst
#     blueprint run bundle -- --test       # and the starter and assets fixture built with the installed tool against it
#     blueprint run release -- test DIR    # archived apps against DIR's bundle
#     blueprint tasks                      # list every task
#     blueprint update                     # refresh Blueprint.lock
#
# The latest numbered Roc release runs both the scripts (roc-stable) and
# the gate (roc). A daily report tests published releases with a nightly.
# To reproduce that report locally, provide roc-nightly on PATH.
#
# The host links AppKit and includes a Zig worker runtime. Both Xcode's
# `swiftc` and `zig` come from the machine. It is Apple silicon only, since
# roc-policy and roc-docs have no x86_64-darwin build; Apple silicon
# cross-compiles the Intel host, and CI's Intel jobs run the scripts with
# `roc-stable` directly (.github/actions/setup-roc-tooling).
app [config] { pf: platform "https://github.com/lukewilliamboswell/roc-blueprint/releases/download/0.16.0/AaHvGQD7YiPWwCoFP2yodtMvyXCX7paXPngb6gCFCtG3.tar.zst" }

import pf.Recipes

# The scripts' tooling compiler (`roc-stable`): every script's `roc` header
# field names this release, and `check` fails until they match. Take numbered
# releases only, skipping release candidates.
tooling = { compiler: "0.1.0" }

roc_stable_program = Fetch("roc-stable", Recipes.roc_release(tooling.compiler))

# The manual's renderer, for `docs` and for `check`'s `manual` stage.
roc_docs_program = Fetch("roc-docs", Recipes.file("https://github.com/lukewilliamboswell/roc-automation/releases/download/tools-0.14.0/roc-docs-{system}"))

# The compiler-pin rules `check`'s `pins` stage enforces with roc-policy,
# roc-automation's source-policy utility: every script under scripts/ pins
# `roc-stable`, nothing the package compiler builds pins a compiler, and every
# example and fixture (tests/apps/ and tests/matrix/) names the platform by its
# checkout path, rewritten to the release URL in each app archive. The
# rules that name no value of this file are
# in the profile, which roc-policy reads only at the digest recorded here.
repository_policy = {
	schema_version: 2,
	roots: ["platform", "examples", "bench", "glue", "cli", "scripts", "tests"],
	# The app tool's build output, whose development bundles are symlinks.
	exclude: ["**/.macos/**"],
	profiles: [{ name: "repository", path: "scripts/repository-policy.roc.txt", definition: "profile", sha256: "9ba410a28f7d711a41ad250e55af4e11d96594e99058ef529aa7fdbaeb4222bd" }],
	rules: [{ id: "tooling/pin", kind: CompilerPin, include: ["scripts/**/*.roc"], value: tooling.compiler }],
	overrides: [],
}

config = [
	Name("roc-native-macos"),
	Systems(["aarch64-darwin"]),
	Environment(
		"dev",
		[
			# roc-policy checks the compiler pins (`check`'s `pins` stage); it
			# is a released roc-automation utility, locked by digest.
			Programs([
				roc_stable_program,
				Fetch("roc", Recipes.roc_release(tooling.compiler)),
				roc_docs_program,
				Fetch("roc-policy", Recipes.file("https://github.com/lukewilliamboswell/roc-automation/releases/download/tools-0.14.0/roc-policy-{system}")),
				Fetch("release-package", Recipes.file("https://github.com/lukewilliamboswell/roc-automation/releases/download/tools-0.14.0/release-package-{system}")),
			]),
			# The scripts and roc-star suites, including transitive packages.
			RocPackages([
				"https://github.com/roc-lang/basic-cli/releases/download/0.28.1/7brgwR8YUqfeGrkdfF1V4GPPN7DnP7ftqub9KcrTEZtr.tar.zst",
				"https://github.com/roc-lang/http/releases/download/1.0.0/6ZUwqYhCS8PU9Mo6MF7oV82ET2o7KYb57CLKDq4cq4sS.tar.zst",
				"https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
				"https://github.com/lukewilliamboswell/rocsat/releases/download/0.0.2/3vAUWAXKSUvBxELd63BG4FjmGjgrJoHscu2GVFQTHhu.tar.zst",
			]),
			# `swiftc` and `zig` compile the host and `libtool` archives it
			# (scripts/build.roc), `nm` lists its references for the stub audit,
			# `xcodebuild` names the Xcode in the host's fingerprint and a
			# release's notes, `curl` downloads the locked linker inputs,
			# `python3` serves the bundle to its consumer tests (scripts/bundle.roc,
			# scripts/release.roc), `shasum` takes the digests the checks,
			# fingerprints and release files need, `git` lists the tracked files
			# the checks read, and `zip` and `unzip` write and read the app
			# archives.
			Expect(["env", "uname", "xcrun", "swiftc", "zig", "libtool", "nm", "xcodebuild", "curl", "python3", "sqlite3", "lockf", "shasum", "git", "zip", "unzip"]),
		],
	),
	# The manual (docs/index.adoc) as a website, static Markdown and three PDFs,
	# rendered by roc-automation's released roc-docs, locked by digest. It
	# needs no compiler; docs.yml publishes .docs-out/site to GitHub Pages.
	Environment(
		"docs",
		[
			Programs([roc_docs_program]),
			Expect(["sh", "realpath", "python3"]),
		],
	),
	# The workflows' GitHub-facing steps (scripts/workflow.roc), which ask
	# GitHub through `gh` with the job's token.
	Environment(
		"github",
		[
			Programs([roc_stable_program]),
			RocPackages([
				"https://github.com/roc-lang/basic-cli/releases/download/0.28.1/7brgwR8YUqfeGrkdfF1V4GPPN7DnP7ftqub9KcrTEZtr.tar.zst",
				"https://github.com/roc-lang/http/releases/download/1.0.0/6ZUwqYhCS8PU9Mo6MF7oV82ET2o7KYb57CLKDq4cq4sS.tar.zst",
			]),
			Expect(["gh"]),
		],
	),
	Environment("nightly", [Expect(["roc-nightly"])]),
	Shell("default", [Use("dev")]),
	# The per-pull-request gate: compiler pins, formatting, the scripts'
	# tests, the app tool's tests, the build, `roc test`, the examples'
	# and fixture apps' specs, the build matrix (the arith fixture and the workers
	# example built and run with every `--opt` and `--specialize`, arith for
	# every Mac target) and the
	# bundle with its consumer test.
	# `check -- STAGE...` runs only the named stages, in order.
	Task("check", [Use("dev"), Run(["scripts/check_all.roc", "--"])]),
	# The last whole check's recordings: `-- keep` or `-- compare [COMMIT]`.
	Task("captures", [Use("dev"), Run(["scripts/captures.roc", "--"])]),
	# The host, linker inputs, examples and fixture apps (scripts/build.roc):
	# `-- --platform`, `-- NAME...`, `-- --link-inputs DIR`, `-- glue [--check]`
	# and `-- host [--fingerprint | --reproduce]`.
	Task("build", [Use("dev"), Run(["scripts/build.roc", "--"])]),
	# The producer of the macOS linker inputs (scripts/link_inputs.roc):
	# `-- build DIR`, `-- stubs DIR`, `-- fingerprint`.
	Task("link-inputs", [Use("dev"), Run(["scripts/link_inputs.roc", "--"])]),
	# One example from the checkout as an app with its name and icon, through
	# the app tool's `dev --bundle`, bringing the host up to date first
	# (scripts/example.roc):
	# `-- NAME`, such as `blueprint run example -- counter`.
	Task("example", [Use("dev"), Run(["scripts/example.roc", "--"])]),
	Task("test-models", [Use("dev"), Run(["scripts/models.roc", "--"])]),
	Task("test-host", [Use("dev"), Run(["scripts/host_tests.roc", "--"])]),
	Task("test", [Use("dev"), Run(["scripts/check_all.roc", "--", "test"])]),
	# Stage the pure platform, run the gate suites, or take longer profiles.
	Task("prepare-star", [Use("dev"), Run(["scripts/star.roc", "--", "prepare"])]),
	Task("test-star", [Use("dev"), Run(["scripts/star.roc", "--", "test"])]),
	Task("bench-star", [Use("dev"), Run(["scripts/star.roc", "--", "bench"])]),
	Task("examples", [Use("dev"), Run(["scripts/check_all.roc", "--", "examples"])]),
	# The platform bundle an app's header names: builds the platform's
	# native inputs, then `roc bundle`s the platform modules, libhost.a, the
	# generated linker stubs and the notices into build/platform/.
	# `-- --output-dir DIR`, `-- --prebuilt` (skip the build) and `-- --test`
	# (serve it on localhost and init, build and test the starter against it
	# with the app tool).
	Task("bundle", [Use("dev"), Run(["scripts/bundle.roc", "--"])]),
	# The release steps after the bundle (scripts/release.roc), which
	# .github/workflows/release.yml runs: `-- tool VERSION DIR [--base-url URL]`
	# makes the app tool, `-- archive VERSION DIR` stages the examples and archives
	# the fixtures, `-- record VERSION DIR` writes the judged examples ZIP,
	# `-- test DIR [--require-fixtures | --binaries BIN]`
	# runs each archived app against DIR's bundle served on localhost (and inits,
	# builds and tests the starter with the tool installed from DIR), and
	# `-- notes VERSION DIR OUT` renders the release notes.
	Task("release", [Use("dev"), Run(["scripts/release.roc", "--"])]),
	Task("release-suite", [Use("dev"), Run(["sh", "-c", "test -n \"$RP_OUTPUT\" || export RP_OUTPUT=build/release; RP_COMPILER=roc-stable RP_CASE_TIMEOUT_MS=300000 release-package test-archive"])]),
	# The tooling compiler, as a log records it.
	Task("tooling-version", [Use("dev"), Run(["roc-stable", "version"])]),
	# The workflows' steps that ask GitHub or hand values to later steps
	# (scripts/workflow.roc): `-- validate`, `-- select`, `-- download TAG DIR`,
	# `-- files VERSION DIR` and `-- summary VERSION DIR NOTES`.
	Task("workflow", [Use("github"), Run(["scripts/workflow.roc", "--"])]),
	# The manual, into .docs-out/: `site/`, roc-native-macos.pdf,
	# roc-native-macos-reference.pdf and roc-native-macos-contributors.pdf.
	Task("docs", [Use("docs"), Run(["python3", "-I", "scripts/docs.py"])]),
	Task("docs-api", [Use("dev"), Run(["roc", "docs", "--output=.docs-out/site/api", "--search-config=docs/search-config.tsv", "platform/main.roc"])]),
	# The renderer's resolved path, for actions/blueprint-tool.
	Task("docs-path", [Use("docs"), Run(["sh", "-c", "realpath \"$(command -v roc-docs)\""])]),
]
