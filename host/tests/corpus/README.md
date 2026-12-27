Both files come from the mount of `examples/todos/src/main.roc` at
`81c64f83068f6b95d514a3239cbcf3508fb3278c`. The app uses the engine
package pinned by that revision's `platform/main.roc` and was built for
`arm64mac` with Roc `nightly-2026-11-30-67e986d` and Xcode 26.3
(build 17C529).

To record them, build a scratch copy of the host that prints the bytes
returned by `Roc.keysForHost()` in `EngineInstance.declarations()`. In the
scratch host's entry point, seed `LocalStorage` with key `todos` and
value `-One`, create an `EngineInstance`, print the bytes returned by
`mount(now: Date(timeIntervalSince1970: 0))`, and drop the instance.
Run the app with `--spec DIR` and lowered steps on standard input to use in-memory storage.

- `todos-declarations.bin` contains the 58 bytes returned by
  `roc_engine_keys` at boot.
- `todos-row-template.bin` contains the first `TEMPLATE` payload in the
  mount batch. Opcode 7 is at offset 3572, followed by ID 1 and a payload
  length of 975. The file contains exactly the payload from offset 3581.
