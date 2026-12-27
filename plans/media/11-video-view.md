---
title: Show a video in a view
area: media
kind: feature
size: M
depends_on: []
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/elements/VideoKind.swift (new), host/elements/ElementRegistry.swift, host/driver/, host/interfaces.json, host/PROVENANCE.md, host/tests/VideoTests.swift (new), cli/Spec.roc, scripts/src/Spec.roc, tests/apps/video, tests/star/ui/BuilderCost.roc, docs/files.adoc, docs/ui.adoc, docs/specs.adoc, docs/security.adoc, docs/accessibility.adoc, docs/architecture-views.adoc, docs/search-config.tsv]
---

This plan waits for the user. The question is: does an app that you have in mind show a film inside its window, or is Quick Look enough? `Files.quick_look` plays a movie in the system's panel, with its controls. That serves a person who wants to see what a file is. It doesn't serve a film that belongs to the page, such as a lesson beside its text or a clip with notes. No app here has one. If Quick Look is enough, delete this plan.

Once this lands, an app can show such a film, and the person plays it with the controls that they know from other Mac apps.

## Proposed API

```roc
Ui.video : Signal(ctx, [NoFile, Show(File)]), VideoProps(ctx) -> Elem(ctx)

VideoProps(ctx) := {
	label : Signal(ctx, Str),
	on_end : [Ignored, Handled(HandlerOf(ctx, {}))] ?? Ignored,
	on_fail : [Ignored, Handled(HandlerOf(ctx, VideoFailure))] ?? Ignored,
	width : Length ?? Auto,
	height : Length ?? Auto,
	squeeze : Squeeze ?? Standard,
}

VideoFailure : [NotAVideo, Protected, Unreadable]
```

It takes a `File`, as `Ui.file_image` does. A clip that the app ships comes through `Files.asset`. It needs no grant, because who has the file may read it.

The controls are those of macOS, `AVPlayerView`: play, pause, position, volume, the keys and the menu of captions. The page hears only the end and a failure, so a film that plays makes no turns.

## First step: what the frameworks cost every app

Every app links every library of the catalog, so AVFoundation and AVKit would load in apps without a video too. Record the launch and the memory of Counter with and without them, once each. If the difference shows, the host must load them when the first view is made, and that is part of this plan. If that can't be done well, come back to the user before going on.

## Host work

- **The view.** `VideoKind` holds one `AVPlayerView` with one player. Another file, `NoFile` or the end of the view stops the player and lets go of the file. A notice names the item that it is about, and one from an item that has gone is dropped.
- **The path.** The player needs one. Quick Look has the code for the present path of a file and for the name of one that a job built, and both share it. Part of a file, from `slice`, is copied first, as for an upload.
- **Only this file.** A playlist (`.m3u8`) or a movie that refers to others can name addresses on the network, and would go around `Grants.http`. The host refuses playlists as `NotAVideo` and forbids the player every reference to another file or address.
- **Outside the window.** No full screen, picture in picture or sharing. Look at what the player tells the system's Now Playing by itself, and turn it off if an app didn't ask for it.
- **The catalog.** About six symbols: the player, its item, the asset, the view, and the notices of the end and of a failure. Each has its evidence in `host/PROVENANCE.md`.

## Left out

Playing and pausing from the app, the position, seeking, steps of a frame, speed, volume, `.srt` and `.vtt` files, video from the network, many videos in a list, and shaders that read a frame. An app that needs its own controls gets commands and a status like those of `Audio`, as a plan of its own.

## Tests

- **Specs.** The player is an edge, as the panel of Quick Look is. In a spec no player is made and nothing is decoded or heard. `(expect-video "Lesson" "intro.mp4")` says which file the view holds, `(end-video "Lesson")` and `(fail-video "Lesson" not-a-video)` act as the player, and the dump has the label and the name of the file. `tests/apps/video` has the end, each failure and another file.
- **Host tests.** Another file while one opens, removal while playing, a late notice, a file that is no video, a playlist, a reference to a loopback server that must hear nothing, and a slice. One test has the real player open a tiny clip that the test makes, muted and without a window.
- **No model and no bench.** One view on the main thread owns its player, and nothing on our side grows with the length of a clip.

## Documentation

- `docs/files.adoc`: show a film beside "Show a picture that the user gave", and when Quick Look is the better choice.
- `docs/ui.adoc`, `docs/specs.adoc`: the builder and the steps.
- `docs/security.adoc`: which process decodes a stranger's film. Find that out first.
- `docs/accessibility.adoc`: the label, the names that the player gives its controls, and captions in the style that the person set. A person checks this by ear.

## Performance

- **What can grow:** the length and the size of a clip, and the number of views.
- **Record:** the spec of `tests/apps/video`, and one run by a person of a clip of some minutes.
- **Expected cost:** no turn while a clip plays, none for a view at rest, and one for the end or a failure. No frame passes through the app's own code.
- **Look for:** a player or a file that is left after another file or the end of the view.
- **Queries:** `turns` and `resources`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Done when

- [ ] The user has named the app.
- [ ] The first step's figures are in the pull request, and an app without a video doesn't pay.
- [ ] A person plays a clip with the system's controls and with VoiceOver, the specs and host tests above pass, and nothing in a file reaches the network.
