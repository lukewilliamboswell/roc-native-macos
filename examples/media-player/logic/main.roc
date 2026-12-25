## Pure Roc decisions and data types shared by the app and the suites
## in `tests/star/`. Put parsing, validation and file formats here so they can
## run without the macOS platform.
##
## To add a module, create `logic/<Name>.roc` and expose its type in the
## package header below. Callers can then write `import logic.Name`.
## See `src/main.roc` for the app and `tests/star/correctness.roc` for checks.
package [Eq, Gallery, JsonValue, Leave, Library, Lyrics, Pairing, Prefs, Presentation, Preset, Queue, SavedQueue, Scene] {}
