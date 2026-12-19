---
title: Link the system's SQLite and add its functions to the linker catalog
area: observatory
kind: tooling
size: S
depends_on: ["Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [host/interfaces.json, host/SqliteLibrary.swift (new), host/tests/SqliteLibraryTests.swift (new), host/PROVENANCE.md, scripts/src/LinkInputs.roc, docs/architecture-build.adoc, docs/conventions.adoc]
---

The host links the SQLite that macOS ships, `/usr/lib/libsqlite3.dylib`,
where the Windows host uses the system's `winsqlite3.dll`. Today the host
links no database library: `host/interfaces.json` names fifteen libraries
and none of them is SQLite. This issue adds the library and the fifteen
functions the recorder calls to the catalog, and a small Swift face over
them with two checks. Its
first caller is "Record ticks and turns to a SQLite capture with
ROC_HOST_OBSERVE". The platform bundles nothing for it, so the version and
the build options are Apple's and differ from one macOS to the next.

## Host work

### The catalog entry

One library joins `host/interfaces.json`:

```json
{
  "name": "libsqlite3",
  "path": "usr/lib/libsqlite3.tbd",
  "install_name": "/usr/lib/libsqlite3.dylib",
  "evidence": "SQLite, which macOS ships at /usr/lib/libsqlite3.dylib (Apple, Mac Technology Overview, Core Services Layer: \"The SQLite library is located at /usr/lib/libsqlite3.dylib\"). Its functions are sqlite.org's public C interface, and its source is in the public domain.",
  "symbols": []
}
```

`symbols` holds the fifteen below. The install name's evidence is Apple's
public developer documentation, the first class `host/PROVENANCE.md`
admits, and the page states the path outright. It is in Apple's
documentation archive and was last updated on 2015-09-16. No Apple
open-source project publishes this library:
`apple-oss-distributions/SQLite` and `opensource.apple.com/source/SQLite/`
both answer 404.

Each symbol's evidence is its page in sqlite.org's C interface reference.
The recorder calls fifteen functions:

| Symbol | Page under `sqlite.org/c3ref/` | The recorder's use |
|---|---|---|
| `_sqlite3_libversion` | `libversion.html` | The version written to the capture's `metadata` and named in a failure |
| `_sqlite3_threadsafe` | `threadsafe.html` | The check that the build has mutexes |
| `_sqlite3_open_v2` | `open.html` | Open the capture, creating it |
| `_sqlite3_close_v2` | `close.html` | Close it at exit |
| `_sqlite3_exec` | `exec.html` | The schema, the pragmas, `BEGIN` and `COMMIT` |
| `_sqlite3_errmsg` | `errcode.html` | SQLite's own message in a failure sentence |
| `_sqlite3_prepare_v2` | `prepare.html` | One insert a table, prepared once |
| `_sqlite3_step` | `step.html` | Run an insert, read a pragma's answer |
| `_sqlite3_reset` | `reset.html` | Reuse an insert for the next row |
| `_sqlite3_finalize` | `finalize.html` | Release a statement |
| `_sqlite3_bind_int64` | `bind_blob.html` | Integer columns |
| `_sqlite3_bind_text` | `bind_blob.html` | Text columns |
| `_sqlite3_bind_null` | `bind_blob.html` | An absent value |
| `_sqlite3_column_int64` | `column_blob.html` | Read an integer answer |
| `_sqlite3_column_text` | `column_blob.html` | Read a pragma's text answer |

"Query SQLite databases from a worker job with `Sqlite`" adds its own
thirty-two functions to the same entry. Twelve of them are in the table
above, so the entry holds thirty-five once both have landed. Whichever
issue lands first creates the entry, with the install name and the
evidence above.

### How Swift sees it and how it is linked

`host/SqliteLibrary.swift` writes `import SQLite3`, the SDK's module on
the pinned Xcode. That is how the host sees every other C library today:
`import Foundation` brings libSystem's declarations, and
`host/Files.swift:24` imports `CommonCrypto`. The rule about SDK material
covers what is redistributed as a linker input, and what the compiler
reads is outside it. The linker input here is the stub generated from the
catalog entry above, whose facts come from Apple's page and sqlite.org.
No build flag changes.

The import is also what gets the stub linked. Roc's linker passes
`-L <sysroot>/usr/lib`, names `-lSystem`, and passes each framework stub
it finds (roc-lang/roc `src/cli/linker.zig:700-719`), so a stub under
`usr/lib` is linked only when an object in `libhost.a` asks for it by
name, as Swift's objects ask for `-lobjc` and `-lswiftFoundation`. An
object that imports `SQLite3` asks for `-lsqlite3`. A probe shows it: a
file with `import SQLite3` that calls `sqlite3_threadsafe()`, compiled by
the pinned Xcode's `swiftc` with `-c -parse-as-library` and
`-disable-autolink-frameworks`, has an `LC_LINKER_OPTION` of `-lsqlite3`
in its object beside `-lobjc` and the Swift libraries, and `nm -u` on it
names `_sqlite3_threadsafe`. So `-disable-autolink-frameworks` leaves the
request in place.

Swift imports the module's integer constants as `Int32`. It does not
import `SQLITE_TRANSIENT`, a cast of -1 to a function pointer, so
`SqliteLibrary` defines it once as
`unsafeBitCast(-1, to: sqlite3_destructor_type.self)`.

Swift does not import a variadic C function, and SQLite has two that set
options, `sqlite3_config` and `sqlite3_db_config`. The recorder needs
neither. The threading mode of a
connection is a flag to `sqlite3_open_v2`. Every other setting the
recorder makes is a pragma.

### `host/SqliteLibrary.swift`

A thin face over the C functions, in the raw-pointer style the recorder
is written in, and the one file of the host that imports `SQLite3` until
the worker module's joins it. It opens a connection with flags the caller gives, runs
text with `sqlite3_exec`, prepares a statement, binds the three kinds of
value, steps, resets, reads an integer or a text column, and closes. Every
failure comes back as one sentence that carries SQLite's own message from
`sqlite3_errmsg`.

It makes two checks, because the host cannot choose the build:

| What the recorder needs | It fails when | The sentence |
|---|---|---|
| A build with mutexes, since the writer's thread uses SQLite while other threads of the host may | `sqlite3_threadsafe()` answers 0 | `this Mac's SQLite 3.x.y was built without thread safety` |
| Write-ahead logging on the capture's volume | `PRAGMA journal_mode = WAL` answers anything but `wal` | `SQLite could not put PATH in write-ahead mode (it answered delete)` |

What happens next is the caller's: the recorder prints the sentence and
runs unrecorded, or stops when the run asked for `lossless`. There is no
check of the version, because the recorder's schema uses nothing newer
than `WITHOUT ROWID` tables, which SQLite has had since 3.8.2 in 2013.

### What the system's build has

These were measured on macOS 26.3.1 (build 25D771280a), on the library
itself: a Swift program compiled against declarations written by hand
from sqlite.org's reference and linked against a hand-written stub that
names `/usr/lib/libsqlite3.dylib`, run for arm64 and for x86-64 under
Rosetta. The stub is of the form the catalog generates, so the run also
shows that this install name loads. The program's files and its output
accompany this draft (`spike-sqlite/`).

| Question | On macOS 26.3.1 | The recorder |
|---|---|---|
| Version | 3.51.0, an Apple build whose source id ends `apl` | Records it, relies on none |
| Thread safety | `THREADSAFE=2`, the multi-thread mode | One connection, used only by the `roc-observe` thread and opened with `SQLITE_OPEN_NOMUTEX`. A caller that shares a connection between threads asks for `SQLITE_OPEN_FULLMUTEX`, which SQLite honours in any build with mutexes |
| Write-ahead logging | Present: the pragma answered `wal` and 20,000 rows were written and read back | Needs it, and checks it |
| The authorizer and the progress handler | Present: an authorizer refused a read and a progress handler stopped a query | Uses neither. The worker module does |
| FTS5, JSON, the math functions | Present: `ENABLE_FTS5`, `ENABLE_MATH_FUNCTIONS`, and JSON not omitted. Each ran | Uses none. The query pack runs in the reader's `sqlite3` program |
| Extension loading | Compiled out (`OMIT_LOAD_EXTENSION`): `load_extension()` is no such function | Uses none |
| Double-quoted strings | Accepted (`DQS=3`) | Done without, see below |
| Defaults | `checkpoint_fullfsync` is on, where sqlite.org's default is off | The writer sets every pragma it relies on |

The `sqlite3` program is a separate build of the same source. It reports
the same source id as the library and seventy-three compile options, the
library's seventy-one and two more (`ENABLE_DBPAGE_VTAB`,
`ENABLE_EXPLAIN_COMMENTS`). So `PRAGMA compile_options` in the program is
close to the library's answer and is not the library's answer.

Nothing public was found that states the version or the options of macOS
15, the host's floor. A community table of bundled versions stops at
macOS 13.2 (SQLite 3.39.5). The gate's runner is `macos-15`, so the test
below prints what that system has and makes both checks there.

### Double-quoted strings

Apple's build reads a double-quoted name that matches no column as a
string, where a stricter build refuses the statement. The only switch a
connection has is `sqlite3_db_config`, which Swift cannot call. So the
host does without: no statement the host holds contains a double quote.
Names are bare, lowercase and never a keyword, strings take single quotes,
and every value is bound. A test asserts the first of those on the
statements' text.

### What a capture's reader may assume

A capture does not depend on which macOS wrote it. sqlite.org commits to
the file format: since 3.0.0 a newer SQLite always reads and writes a file
an older one made, and an older one reads a newer one's file unless the
file uses a feature the older one lacks. The capture uses two such
features: write-ahead logging, which a reader has from 3.7.0, and the five
`WITHOUT ROWID` tables of the schema it shares with Windows, which a
reader has from 3.8.2. So a reader needs SQLite 3.8.2 or later and needs
nothing else of its version. The recorder's schema must stay that way: a
change to it that needs a newer SQLite to read is a change to this promise
and to the capture reference.

### Cost

Every app's binary gains one load command, for a library that is already
on the Mac. Nothing is bundled, so `sbom/composition.json` and
`THIRD_PARTY_LICENSES.md` do not change.

## Modelling

None. A catalog entry and a face over C calls have no state machine and no
pure Roc of their own; the writer that uses them is modelled in "Record
ticks and turns to a SQLite capture with ROC_HOST_OBSERVE".

## Tests

An `expect` in `scripts/src/LinkInputs.roc`, beside the one for `libobjc`
(`:453`), generates the stub for a `libsqlite3` entry and compares its
install name and its sorted symbols.

`host/tests/SqliteLibraryTests.swift` runs in the host's test program.
That program is linked by `swiftc` against the Xcode SDK, where
`-lsqlite3` finds the same system library an app loads. The tests print
`sqlite3_libversion()` and `sqlite3_threadsafe()` to the gate's log, so
the floor's answers are on record for `macos-15` and `macos-15-intel`.
They make both checks. They open a capture in a temporary directory, write
20,000 rows through one prepared insert with each of the three binds, and
read them back through a second connection while the first is still open.
They open a path in a directory that does not exist and compare the
sentence. They assert that no statement text in `SqliteLibrary` holds a
double quote.

The build's audit already fails on a SQLite symbol `libhost.a` references
and the catalog lacks. The `examples` stage links every example with
Roc's linker and runs Counter's first spec, so a stub that is not linked,
or an install name the system does not have, fails there: an app whose
load command names a missing library does not start.

## Documentation

- `docs/architecture-build.adoc`, "Linker inputs: no Apple SDK files"
  (explanation): SQLite joins the sentence that lists what an app's
  binary loads. A new paragraph says that a `usr/lib` stub is linked when
  an object asks for it by name, that `import SQLite3` carries that
  request, and that the library's version and options are the system's.
- `host/PROVENANCE.md`, "Where the catalog's facts come from": the
  evidence list gains sqlite.org's C interface reference for SQLite's
  functions and Apple's Mac Technology Overview for the library's
  location.
- `docs/conventions.adoc`, "Constraints to build with" (reference): a
  SQLite function the host starts to call joins the catalog in the same
  change, with its page on sqlite.org; a variadic one cannot be called; no
  statement the host holds contains a double quote.

Nothing changes for an app author until the recorder lands, so the
author's chapters are untouched.

## Examples

None. No app changes, and the first thing an author sees of this library
is a capture, which "Record ticks and turns to a SQLite capture with
ROC_HOST_OBSERVE" shows with Contacts (`examples/contacts`).

## Open questions

- Is a page in Apple's documentation archive, last updated in 2015, enough
  evidence for the install name? Recommendation: yes. It is Apple's public
  developer documentation and it names the path outright. The probe in
  `spike-sqlite/` agrees with it on macOS 26.3.1, and is offered as a
  check on the evidence and never as evidence, since installed software
  supplies nothing to the catalog.
- Should the host load the library on demand, as Windows does? The
  Windows host calls `LoadLibrary` the first time SQLite is wanted and
  looks each function up by name, so an app that never records loads
  nothing and a missing function is a sentence. Here that is `dlopen` and
  `dlsym`, with no catalog entry for SQLite at all. Recommendation: no.
  The catalog's review is what this platform has for every other system
  function, a stub costs an app one load command for a library the system
  already holds, and calls through looked-up pointers are harder to read
  in Swift than declared functions.

## References

- Apple, Mac Technology Overview, "Core Services Layer" (updated
  2015-09-16):
  https://developer.apple.com/library/archive/documentation/MacOSX/Conceptual/OSX_Technology_Overview/CoreServicesLayer/CoreServicesLayer.html
- https://www.sqlite.org/c3ref/funclist.html, and under it
  `libversion.html`, `open.html`, `bind_blob.html`
- https://www.sqlite.org/c3ref/c_open_autoproxy.html (the open flags'
  values), https://www.sqlite.org/rescode.html (`SQLITE_OK`, `SQLITE_ROW`,
  `SQLITE_DONE`)
- https://www.sqlite.org/threadsafe.html (the three threading modes, the
  per-connection flags, `sqlite3_threadsafe`)
- https://www.sqlite.org/formatchng.html (the file format's
  compatibility), https://www.sqlite.org/wal.html,
  https://www.sqlite.org/withoutrowid.html (3.8.2 or later to open a
  file that has such a table)
- https://www.sqlite.org/quirks.html ("Double-quoted String Literals Are
  Accepted"), https://www.sqlite.org/pragma.html (`journal_mode`,
  `checkpoint_fullfsync`)
- https://github.com/yapstudios/YapDatabase/wiki/SQLite-version-(bundled-with-OS),
  a community table of the SQLite each macOS bundles, to 13.2
- `host/PROVENANCE.md`, `host/interfaces.json`, `host/Files.swift:24`,
  `scripts/src/Build.roc:101-118`, `scripts/src/LinkInputs.roc:453`,
  `docs/architecture.adoc:1325-1402` in roc-native-macos
- roc-lang/roc `src/cli/linker.zig:696-722` (what Roc's macOS link names)
- Windows precedent: `host/src/observe/sqlite.rs:111-170` in
  roc-native-windows, which declares the functions it calls and loads
  `winsqlite3.dll` on demand
- "Query SQLite databases from a worker job with `Sqlite`"
