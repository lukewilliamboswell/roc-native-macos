---
title: Add Ui.window to set a window's title, size limits and starting placement
area: windows
kind: feature
size: M
depends_on: ["Take roc-signals engine 0.10.0 and own the platform's services", "Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/App.swift, host/Host.swift, host/Views.swift, host/Dump.swift, host/Spec.swift, host/interfaces.json, cli/Spec.roc, scripts/src/Spec.roc, examples/todos, docs/ui.adoc, docs/windows.adoc, docs/architecture-views.adoc, docs/specs.adoc, docs/conventions.adoc, models/window_frame.qnt, tests/star/window, tests/apps/windows, docs/contributing.adoc]
---

An app wraps its root in `Ui.window(props, content)` to title its window, give it a subtitle, open it at a chosen size and place, bound how far the user can resize it, or fix its size. Today the host makes the one window itself, with a fixed style mask and a 360 by 200 point rectangle (`host/App.swift:24-28`), titles it with the process name (`host/App.swift:29`) and centres it (`host/App.swift:42`). `sync` then fits the window to its content on every layout pass, makes the content's fit the minimum size and sets no maximum (`host/Views.swift:918-924`). The one window setting an app can reach is the engine's `Title` command (`host/Host.swift:378-379`), which becomes the platform's own `Engine.title` service command on engine 0.10.0 (see "Take roc-signals engine 0.10.0 and own the platform's services").

## Proposed API

```roc
## The text in a window's title bar: the app's name, or the app's own text.
WindowTitle : [AppTitle, Title(Str)]

## One side of a size limit, in points of content.
BoundDim : [Unconstrained, Points(U32)]

## A size limit's two sides; name only the side that is bound.
WindowBoundAxes := {
	width : BoundDim ?? Unconstrained,
	height : BoundDim ?? Unconstrained,
}

## How small or how large the user can make a window's content.
WindowBounds : [Unbounded, Constrained(WindowBoundAxes)]

## Where a window opens and how big, read once when the window is made.
## `At` is the top-left corner of its frame, in points from the top-left
## corner of the primary display with y growing downwards; a display to
## the left of or above the primary one has negative coordinates. `FitContent`
## sizes the window to its content; `Size` is the content's size in points.
WindowStartup := {
	position : [SystemPosition, Centered, At({ x : I32, y : I32 })] ?? SystemPosition,
	size : [FitContent, Size({ width : U32, height : U32 })] ?? FitContent,
}

## A window's title bar, limits and starting placement.
WindowProps(ctx) := {
	title : Signal(ctx, WindowTitle) ?? Engine.const(AppTitle),
	subtitle : Signal(ctx, Str) ?? Engine.const(""),
	startup : WindowStartup ?? {},
	min_size : Signal(ctx, WindowBounds) ?? Engine.const(Unbounded),
	max_size : Signal(ctx, WindowBounds) ?? Engine.const(Unbounded),
	resizing : [Resizable, FixedSize] ?? Resizable,
}

## The app's window, as its outermost element.
window : WindowProps(ctx), Elem(ctx) -> Elem(ctx)
```

```roc
Ui.window(
	{
		subtitle: cells.left.signal().map(items_left),
		startup: { size: Size({ width: 520, height: 640 }) },
		min_size: Engine.const(Constrained({ width: Points(360), height: Points(300) })),
	},
	content,
)
```

The names and shapes of `WindowTitle`, `WindowStartup`, `WindowBounds` and `BoundDim` follow roc-native-windows, with four changes. `Dip` is `Points`, the unit AppKit and the rest of `Ui` use. `SystemSize` is `FitContent`, because a macOS window sizes itself to its content today and that stays the default. `At` is in points from the primary display's top-left corner, where Windows takes virtual-screen pixels. `subtitle` and `resizing` are new: `NSWindow` has a subtitle and a resizable style, and Windows has neither.

`Ui.window` stays optional. An app whose root is a plain stack gets every default, which is today's window.

## Host work

`Ui.window` is an `Engine.element("ui-window", attrs, [content])`. The element has no view: its one child takes its place under the root stack, as a `ui-hover`'s child does (`host/Views.swift:193`). It must be the only element under the root; anything else is a fatal error that says `Ui.window` must be the outermost element.

The attributes use the Windows host's words where the meaning is the same (roc-native-windows `platform/Ui.roc:270-301`):

| Attribute | Values | AppKit |
|---|---|---|
| `window-title` | `app`, or `text:` and the title | `NSWindow.title` |
| `subtitle` | text; empty removes it | `NSWindow.subtitle` |
| `min-size`, `max-size` | `unbounded`, or `W,H` with `unconstrained` for an open side | `contentMinSize`, `contentMaxSize` |
| `startup-position` | `system`, `centered`, or `X,Y` | `center()`, or `setFrameTopLeftPoint` after converting to AppKit's bottom-left coordinates |
| `startup-size` | `fit`, or `W,H` | `setContentSize` |
| `resizing` | `resizable`, `fixed` | `.resizable` in `styleMask` |

A value outside this grammar is a fatal error naming the attribute, as every other look attribute is (`host/Views.swift:342`).

This issue is written for engine 0.10.0, where `TITLE` is no longer an engine opcode and the platform owns `Engine.title` as a service command. `Ui.window`'s `title` replaces that command, which is removed: an unknown command kind is already a fatal error in the host. A prop names the window it titles, and a command cannot once there are several windows.

`AppTitle` is the bundle's `CFBundleDisplayName`, which the tool already writes (`cli/App.roc:344`). A bare program has no bundle, so it keeps the process name it shows today.

The sizing rule in `sync` gains a second mode and the limits. A `FitContent` window keeps today's rule. A `Size` window opens at that content size, clamped to the room its screen has (`windowRoom`, `host/Views.swift:860-865`), and after that the host only grows it when its content needs more, which is the rule a window holding a scroll area or list follows today (`host/Views.swift:921`). The minimum is the larger of the content's fit and `min_size` on each side, still clamped to the room. Where the content's fit is larger than `max_size`, the window stops at the maximum and the page scrolls, as it does on a small screen (`host/Host.swift:88-91`). When `min_size` is larger than `max_size` on a side the maximum is raised to the minimum, the rule Windows uses (roc-native-windows `platform/Ui.roc:84`). A limit that changes while the window is open applies at once, and a window outside the new limits is resized into them.

The root stack keeps its 20 points of padding (`host/Host.swift:84`). "Add a sidebar and an inspector to the window" removes it when `Ui.panes` is the root, and its panes take slack as a scroll area does, so such a window keeps the size the user gives it under the rule above.

`startup` is read when the `ui-window` element is mounted, before the window is first shown. A reload mounts a fresh engine in the same `NSWindow` (`host/App.swift:76-85`) and does not apply `startup` again, so the window stays where the user left it. `SystemPosition` centres the window, as today. For `At`, the host moves the frame into the visible frame of the screen nearest the point, so a place saved on a display that is no longer attached still opens on screen. AppKit's own constraint only keeps a window's top edge on a screen and leaves its horizontal position alone.

Everything here runs on the main thread. Attribute changes arrive in a batch inside `apply` and take effect before that batch's `sync`.

`NSScreen` is a new class in the AppKit entry of `host/interfaces.json`: converting `At` needs the primary display's frame and the list of screens (`NSScreen.screens`), and the host only reads `window.screen` today. The build's audit names any other symbol the change adds.

This issue needs one thing from the host's structure. The window's settings and sizing state (`window`, `page`, `document`, `flexible`, `relayout`) are fields of the one `Host` object that also owns the engine (`host/Host.swift:22-73`). They need to be the state of a window that a `ui-window` node configures, so that "Open several windows over one store with Ui.windows" can make more than one.

## Modelling

Quint. This issue adds `models/window_frame.qnt`, a model of one window's content size against its limits. Its state is the content's fit, the two limit props, the room the screen has, the window's content size, whether the window is `FitContent` or `Size`, whether it holds a scroll area or list (`flexible`), and whether `startup` has been applied. Its actions are named for the host's transitions: `mountWindow`, `applyStartup`, `sync` (a turn changed the fit), `setLimits` (a `min-size` or `max-size` attribute changed), `userResize`, `refit` (the screen changed) and `reload`. It checks:

- `invSizeWithinLimits`: on each side the size is at least the effective minimum and at most the effective maximum;
- `invMaximumNeverBelowMinimum`: the effective maximum is at least the effective minimum, whatever the two props say;
- `invSizeFitsRoom`: the window never exceeds the room its screen has;
- `invStartupAppliedOnce`: `startup` is applied when the window is made and never again, across `reload`;
- `invFitContentFollowsFit`: a `FitContent` window with no scroll area has its content's fit after every `sync`.

The witness runs worth keeping are `contentOutgrowsMaximumTest`, `minimumAboveMaximumTest`, `limitTightensUnderOpenWindowTest`, `smallScreenClampsStartupSizeTest` and `reloadKeepsUserSizeTest`. Its host test is `host/tests/WindowFrameModelTests.swift`: it replays traces the model generates against the real sizing rule, restates the witness runs as cases of the same name and runs a seeded walk, which needs the rule to be callable without an `NSWindow`. Replay only: every transition is on the main thread. `step` calls each action directly inside `any { … }`, with `nondet` names equal to the action's parameters.

roc-star. This issue adds the `window` family, `tests/star/window/correctness.roc` and `tests/star/window/perf.roc`. The correctness suite generates `WindowTitle`, `WindowBounds` and `WindowStartup` values and holds two properties. Every attribute word decodes back to the value it came from, using a decoder the suite writes from the grammar table above, so the Roc encoders and the documented grammar cannot drift apart. `Title(text)` never produces the word for `AppTitle`, whatever the text: `Title("app")`, an empty title and a title holding a colon or a newline are its seeded examples. The performance suite measures the title word over titles of 64 to 65,536 bytes with `max_growth: Linear`, and the bounds and startup words with `max_growth: Constant`.

## Tests

To-Do (`examples/todos`) has a spec that adds a task and expects the subtitle to follow, and one that runs `(window-size 100 100)` and expects the dumped window at its minimum. `(window-size W H)` exists (`host/Drawing.swift:1405-1409`) and sets the content size directly; it must act as a user's resize does, clamped into the limits.

The cases no real app has go in the fixture app `tests/apps/windows`, which this issue adds: a `FixedSize` window, content taller than `max_size`, a minimum above a maximum, and `At` places on and off the screen.

A spec's window is on the virtual screen (`host/Spec.swift:12-18`), and `(screen-size W H)` changes that screen's room, so the small-screen and off-screen cases need no real display. A dump's `(window :width W :height H …)` line (`host/Dump.swift:13-25`) gains `:title "…"` and `:subtitle "…"` only when the app sets them, so no existing `expect-dump` changes.

`platform/Ui.roc` gets `expect`s for one word of each attribute.

## Documentation

- `docs/ui.adoc`, "The window" (reference): the builder and each prop's default; that `Engine.title` is gone; that `Ui.window` must be the outermost element; the sizing rules (a `FitContent` window follows its content, a `Size` window only grows, the minimum is never below the content's fit, content past the maximum scrolls); what `At` measures from; that a bare program's `AppTitle` is the process name.
- `docs/windows.adoc` (how-to): a new section, "Title and size the window", that walks through To-Do's `Ui.window` call and what the user sees when they resize, and links to the reference.
- `docs/architecture-views.adoc`, "The vocabulary on the wire" (reference table): `ui-window` and its attribute grammar. "Layout" (explanation): the limits in `sync`.
- `docs/specs.adoc`, "Dumps" (reference): the two new fields. "Drawing surfaces and audio" (reference): `(window-size W H)` is clamped as a user's resize is.
- `docs/conventions.adoc`, "The models" (reference), and `docs/contributing.adoc` (how-to): the model and the suites join the lists the two tooling issues add.
- Release notes: "`Ui.window` sets a window's title, subtitle, size limits and starting size and place. Breaking: `Engine.title` is removed; set `title` on `Ui.window`."

## Examples

To-Do (`examples/todos`) takes this as a leaf change. Its window keeps the app's name as its title and shows the count of open tasks as its subtitle ("3 items left"), the way Mail and Finder use a subtitle. It opens at 520 by 640 points and has a minimum size that keeps the entry field and the filter in view.

The new code is one `Ui.window` call around the app's root. Its comments say why the count is a subtitle and the title stays the app's name, why the minimum is the size it is, and what to change for an app whose title is a document's name. To-Do's `README.md` stays a front door and links to "Title and size the window".

## Open questions

- Removing `Engine.title`. roc-native-windows keeps the command beside the prop (`platform/HostEffects.roc:48-50`). I recommend removing it here, so the title has one home and an app with no `Ui.window` shows the app's name. The cost is one breaking line in the release notes.
- `resizing: FixedSize` and equal `min_size` and `max_size` both stop the user resizing. I recommend keeping both: the style removes the resize cursor and the zoom button's effect, and the limits serve a window that resizes on one side only.

## References

- roc-native-windows: `docs/ui.adoc` ("Windows and dialogs"), `platform/Ui.roc:71-119` and `:159-325`, `host/src/surfaces.rs:640-680`.
- https://developer.apple.com/documentation/appkit/nswindow/title
- https://developer.apple.com/documentation/appkit/nswindow/subtitle
- https://developer.apple.com/documentation/appkit/nswindow/contentminsize
- https://developer.apple.com/documentation/appkit/nswindow/contentmaxsize
- https://developer.apple.com/documentation/appkit/nswindow/stylemask-swift.property
- https://developer.apple.com/documentation/appkit/nswindow/center()
- https://developer.apple.com/documentation/appkit/nsscreen/visibleframe
- https://developer.apple.com/documentation/appkit/nsscreen/screens
- https://developer.apple.com/documentation/appkit/nswindow/setframetopleftpoint(_:)
- https://developer.apple.com/documentation/appkit/nswindow/constrainframerect(_:to:)
