---
title: Read declared environment variables at boot, and set them in a spec
area: tooling
kind: feature
size: M
depends_on: ["Take roc-signals engine 0.10.0 and own the platform's services", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Boot.roc, platform/ProgramCore.roc, platform/Engine.roc, host/app/Boot.swift, host/core/Declarations.swift, host/driver/Spec.swift, cli/Spec.roc, scripts/src/Spec.roc, examples/releases, tests/apps/http, docs/develop.adoc, docs/services.adoc, docs/specs.adoc, docs/tool.adoc]
---

An app can read a switch set where it was launched: it declares `env_vars: ["APP_EXPERIMENTAL_FEATURES"]`, and `Engine.boot_env` answers that variable's value before the first frame. An undeclared variable is never visible to Roc, and a spec sees only the variables its `setup` gives, so a developer's shell cannot change a test. Today the app cannot read environment variables: the host reads only its own `ROC_*` settings (`host/core/Settings.swift`) and writes no boot section for app variables.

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

The name and shape follow Windows (`roc-native-windows/platform/Boot.roc:224-233`, `roc-native-windows/platform/Engine.roc:1108-1109`), with exact POSIX case matching on macOS (`app_flag` and `APP_FLAG` are distinct variables).

An app opened from Finder or the Dock gets launchd's environment rather than a shell's exports. Declared variables therefore reach an app started from a terminal (`roc run macos run` or the binary inside `.app`) or via `open --env NAME=VALUE My.app`, while `defaults write` / `-key value` continue to override declared `storage_keys`.

## Host work

- `ProgramCore.ProgramProps` (`platform/ProgramCore.roc`, forwarded in `platform/Engine.roc`) gains `env_vars : List(Str) ?? []`, writing declaration section `12` (`n:u32 (name:str)*`). `Boot.roc` ports boot section `12` decoding (`1:u8 n:u32 (name:str value:str)*`) and exposes `boot_env`, matching `boot_storage` in `O(bytes)` (`Linear`). No roc-signals release or `glue/SwiftGlue.roc` change is needed (`roc_engine_keys` and `roc_engine_init` already pass `List(U8)`).
- At launch on `@MainActor`, `Declarations` (`host/core/Declarations.swift`) validates declared `env_vars` before opening the window: at most `64` names, `1..256` UTF-8 bytes each, no `=` or `0x00`, no duplicate names (checked in `O(N)` with a `Set`), and none starting with `ROC_`. Any violation calls `fatal` naming the variable.
- `host/app/Boot.swift` reads each declared variable once via `getenv` (`host/abi/Runtime.swift` already links it; no new `host/interfaces.json` symbol). A value set to `""` is included (`Ok("")`); a value over `32,768` bytes or containing invalid UTF-8 (checked strictly rather than lossy-decoded) is omitted so `boot_env` sees `Missing`.
- Under `ROC_SPEC`, the host ignores the process environment for `env_vars` and reads `0\tenv\tKEY\tVALUE` setup lines (`host/driver/Spec.swift`) instead. Keys absent from `Declarations.env_vars` are ignored so specs cannot widen declarations. `cli/Spec.roc` (copied byte-identically to `scripts/src/Spec.roc`) rejects duplicate `(env ...)` keys in one `(setup ...)` block, empty keys, or keys containing `=` or NUL.

Values are plain configuration data and grant no capabilities; authority stays in `Grants` (`security/01-add-grants.md`).

## Modelling

Quint: none. Declared environment variables are read once at boot before the first turn, with nothing interleaving.

roc-star: the `boot facts` target in `tests/star/services/correctness.roc` gains section 12: up to 64 valid `(name, value)` pairs round-trip through `boot_env` (including empty values `""` and case-distinct names), undeclared names return `Err(Missing)`, invalid UTF-8 or truncated section bytes return typed decode errors without crashing. `tests/star/services/perf.roc` verifies decoding section 12 is `Linear` in section bytes.

## Tests

`expect`s in `platform/Boot.roc` cover unset keys, empty values `""`, case sensitivity, invalid UTF-8 rejection, >32 KiB value omission, and section limits. `cli/Spec.roc` `expect`s cover `(env ...)` parsing, lowering, and duplicate/empty-key rejection. `tests/apps/http` adds specs with and without `(env ...)` plus a `matrix` check verifying an exported shell variable does not leak into a spec run.

## Documentation

- `docs/develop.adoc`: add "Read declared environment variables" against Releases (declaring, reading, limits, exact case, Finder/Dock vs terminal/`open --env`, and `defaults write`).
- `docs/services.adoc`, "The environment at launch" (reference): document `ProgramProps.env_vars` and `Engine.boot_env`.
- `docs/specs.adoc`, "Setup" (reference): document `(env "KEY" "VALUE")`.
- `docs/tool.adoc`, "When a value is set": update the launch-time row.
- Release notes: "`env_vars` and `Engine.boot_env` read declared environment variables at launch."

## Examples

Releases (`examples/releases`) reads its API base URL from a declared variable (defaulting to GitHub when `Missing`), with comments explaining launch-time config and local server overrides (`docs/develop.adoc`). Edge cases live in `tests/apps/http`.

## Decisions

- **Do not add a typed `UserDefaults` wrapper API**: Declared `storage_keys` already read `UserDefaults.standard` (including `defaults write` and `-key value` launch arguments), keeping one persistence/override path.
- **Let `dev` inherit the shell environment**: `dev` inherits the parent terminal environment (`cli/App.roc:267-272`) so authors can test declared switches locally without extra flags.

## Acceptance Criteria

- [ ] `ProgramCore.ProgramProps.env_vars`, declaration/boot section `12` (`platform/Boot.roc`, `host/core/Declarations.swift`, `host/app/Boot.swift`), and `Engine.boot_env` decode declared variables in `O(bytes)` (`Linear`).
- [ ] `Declarations` rejects `> 64` names, empty/`> 256`-byte names, duplicates, `=`, NUL, and `ROC_*` prefixes with `fatal`; `Boot.swift` omits `> 32,768`-byte and invalid-UTF-8 values while preserving `""`.
- [ ] `cli/Spec.roc` (copied byte-identically to `scripts/src/Spec.roc`) and `host/driver/Spec.swift` isolate spec `env_vars` strictly to `(setup (env ...))` lines for declared keys and reject duplicate/malformed `(env ...)` forms.
- [ ] `tests/star/services/{correctness,perf}.roc`, `Boot` / `Spec` `expect`s, `examples/releases`, and `tests/apps/http` specs pass; `docs/develop.adoc`, `docs/services.adoc`, `docs/specs.adoc`, and `docs/tool.adoc` are updated; `blueprint run check` passes.

## References

- `roc-native-windows/docs/apps.adoc`, "Read declared environment variables"
- `roc-native-windows/docs/spec-runner.adoc`, "Simulate and run effects" (`(env "KEY" "VALUE")`)
- https://developer.apple.com/documentation/foundation/userdefaults/argumentdomain
- https://developer.apple.com/documentation/foundation/processinfo/environment
