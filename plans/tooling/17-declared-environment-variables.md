---
title: Read declared environment variables at boot, and set them in a spec
area: tooling
kind: feature
size: M
depends_on: ["Take roc-signals engine 0.10.0 and own the platform's services", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Boot.roc, platform/Engine.roc, host/Boot.swift, host/Spec.swift, cli/Spec.roc, scripts/src/Spec.roc, glue/SwiftGlue.roc, docs/develop.adoc, docs/specs.adoc, docs/tool.adoc]
---

An app can read a switch set where it was launched: it declares `env_vars: ["APP_EXPERIMENTAL_FEATURES"]`, and `Engine.boot_env` answers that variable's value before the first frame. An undeclared variable is never visible to Roc, and a spec sees only the variables its `setup` gives, so a developer's shell cannot change a test. Today the app has no reading of the environment at all: the host reads `ProcessInfo.processInfo.environment` for its own `ROC_*` settings (`host/Boot.swift:50-52`, `host/Spec.swift:9`) and passes none of it on, and the boot bytes have no section for it (`host/Boot.swift:94-128`).

## Proposed API

```roc
main : Engine.Program(_)
main = Engine.program_store(
	{
		storage_keys: ["theme"],
		env_vars: ["APP_EXPERIMENTAL_FEATURES"],
	},
	|boot| AppStore.initial({ experimental: is_experimental(boot) }),
	|boot| AppView.root(boot),
)

is_experimental : Engine.Boot -> [Experimental, Stable]
is_experimental = |boot|
	match Engine.boot_env(boot, "APP_EXPERIMENTAL_FEATURES") {
		Ok("1") => Experimental
		_ => Stable
	}
```

```roc
## The value a declared variable had when the app started. `Missing` when
## it was unset or not declared; a variable set to nothing answers `Ok("")`.
boot_env : Boot, Str -> Try(Str, [Missing])
```

```scheme
(test "the experimental panel shows when the flag is set"
  (setup (env "APP_EXPERIMENTAL_FEATURES" "1"))
  (steps (expect-visible (button "Experimental"))))
```

The name and shape are Windows' (`roc-native-windows/platform/Boot.roc:224-233`, `roc-native-windows/platform/Engine.roc:1108-1109`), with two differences that follow from macOS.

Names are matched exactly. Windows folds ASCII case because its environment does; a POSIX environment does not, so `app_flag` and `APP_FLAG` are two variables here.

A Mac app opened from Finder or the Dock gets launchd's environment, which holds none of what a shell exports. A declared variable therefore reaches an app started from a terminal (`roc macos.roc run`, or the program inside the bundle) or with `open --env NAME=VALUE My.app`. The manual says so, and names the native way to set a value for an installed app: local storage is `UserDefaults.standard` (`host/Boot.swift:51-56`), so `defaults write com.example.app theme dark` sets the declared storage key `theme`, and a launch argument `-theme dark` overrides it for one launch through the defaults system's argument domain.

## Host work

- `ProgramProps.env_vars` and `boot_env` need a home. `Engine.program_store` here forwards to the engine's (`platform/Engine.roc:1236`), whose props have no such field; Windows declares its own `ProgramProps` over `engine.EngineHost`. "Take roc-signals engine 0.10.0 and own the platform's services" ports that `Boot` and `ProgramCore` with boot sections 1 to 11 and leaves section 12, the environment, out. This issue ports section 12 and asks roc-signals for nothing.
- At launch, on the main thread, the host takes the declared names from the program's declarations (`Declarations`, `host/Boot.swift:10`), reads each with `getenv`, and writes the pairs that are set into a new boot section. Roc decodes it once, in `Boot`, into the facts `boot_env` reads.
- Limits, as on Windows (`roc-native-windows/docs/apps.adoc:363-368`): at most 64 names, each 1 to 256 bytes, with no `=` or NUL, no duplicate, and none starting with `ROC_`, which are the host's own. A declaration that breaks one is a fatal error with the name, at launch. A value over 32,768 bytes, or one that is not UTF-8, is left out, and the variable reads as `Missing`.
- Under `ROC_SPEC` the host reads no real variable for the app. Setup lines `env KEY VALUE` supply them (`host/Spec.swift:97-117`), and a key the app did not declare is ignored, so a spec cannot widen the list.
- No new system symbol: `getenv` is used already (`host/Runtime.swift:50`).

The values are data for the app. They grant nothing; what the app may reach stays with its grants, which belong to the security area.

## Modelling

Quint: none. The variables are read once at launch, before the first turn, and nothing interleaves with that.

roc-star: the "boot facts" target that the engine upgrade adds under `tests/star/services/` gains the environment section. For any list of up to 64 pairs within the limits, encoding then decoding gives back each value through `boot_env`; names that differ only in case are two variables; an undeclared name is `Missing`; bytes that are not a valid section are refused without a crash. Its performance suite gains a workload: decoding is `Linear` in the section's bytes.

## Tests

`expect`s in `Boot` for the decoder, including a key declared and unset, an empty value, and each limit. The fixture `tests/apps/http` has two specs, one with `(env …)` and one without, and the `matrix` stage runs a third with the variable exported in the runner's own environment, which must not reach the app. `cli/Spec.roc` refuses two `(env …)` lines for one key.

## Documentation

- `docs/develop.adoc`: a new how-to, "Read declared environment variables", written against Releases: declaring, reading, the limits, exact-case names, and that an app opened from Finder or the Dock sees none of a shell's variables, with `open --env` and `defaults write` as the ways to set a value for it. `docs/specs.adoc`: a row in "Setup" for `(env …)`. `docs/tool.adoc`: the launch-time row of "When a value is set".
- Release notes: "`env_vars` and `Engine.boot_env` read declared environment variables at launch."

## Examples

Releases (`examples/releases`) reads the base URL of the API it calls from a declared variable, with GitHub's as the value when it is unset. The code's comments say why the URL is a launch-time value and how to add a variable of the reader's own. Running Releases against a local server is a how-to in `docs/develop.adoc`, "Read declared environment variables", and its `README.md` links there. The contrived cases are in the fixture `tests/apps/http`.

## Open questions

- Whether to offer a typed reading of the defaults system as well, for the Finder-launched case. I'd not add one: declared `storage_keys` already read it, and one path is enough.
- Whether `dev` should pass the shell's environment through. It does today, since `roc src/main.roc` inherits it (`cli/App.roc:267-272`), and that is the point of a launch-time switch.

## References

- `roc-native-windows/docs/apps.adoc`, "Read declared environment variables"
- `roc-native-windows/docs/spec-runner.adoc`, "Simulate and run effects" (`(env "KEY" "VALUE")`)
- https://developer.apple.com/documentation/foundation/userdefaults/argumentdomain
- https://developer.apple.com/documentation/foundation/processinfo/environment
