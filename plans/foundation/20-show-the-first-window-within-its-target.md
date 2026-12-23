---
title: Show the first window of an app within its target
area: foundation
kind: fix
size: M
depends_on: []
needs_roc_signals_release: no
touches: [host/app/, host/audio/, host/elements/, host/window/, host/observe/, observatory/queries/, docs/captures.adoc]
---

Every app pays for its start each time it opens. The first turn of a small page takes about as long as its whole target of a mount, and about as much passes before that turn. Once this lands, nothing runs before the first window is drawn that could run after it, and the capture shows an app author where their own start goes.

## What it costs today

A bare AppKit program with a menu bar and one window of the same style shows what no app can avoid. Captures of Counter, the starter and Mandelbrot show the rest.

- **AppKit's own.** Making the `NSApplication`, launching it and making the first window take most of the start in both. AppKit prepares its first window then, and a second one costs a small part of it. None of the settings that the host gives a window costs anything that shows.
- **The starter's first picture.** Its drop zone has a dashed outline and no fill, and the host painted that fill all the same. Core Graphics then blends nothing into each pixel of the layer, which took longer than the first turn. The window was there and didn't react. *Fixed.*
- **The starter's icon.** Its file is much larger than the picture that the page shows, and the main thread decoded it while it drew. *Fixed.*
- **The starter's audio.** After the first picture the host made and started its `AVAudioEngine` on the main thread. The window then waited for the audio system for longer than a frame lasts. *Fixed.*
- **The standard menus and the page's services** take a few milliseconds each before the first turn.

The first start after a build takes longer in every part, because macOS checks and loads a new program. A person seldom sees it, so compare the second start of each program.

## The change

1. **Record the start in parts.** The capture gives the phases of the start as spans on the main thread, and within the first turn a span for the first window and the first view of each kind. The query `launch` lists them, and `findings` can name them as the longest part of a slow mount. *Done.*
2. **Judge what AppKit does besides turns.** `findings` lists a pass of the run loop in which layout and drawing take longer than the target of a tick. *Done.*
3. **Decode an image away from the main thread.** A view asks for its picture when it first draws, at about the size that it is shown. The main thread doesn't wait for it: the place is empty until the picture is there. *Done.*
4. **Start the audio engine away from the main thread.** What an app asks of the player until then waits in order. *Done.* The main thread still waits for the audio system in three places, and none of them is part of the start:
   - `engine.stop()`, when a source is closed or one of another format replaces it.
   - Adding and removing the notification that measures the signal, when the first subscription or surface starts to read it and when the last one ends.
   - Asking the engine for its device before each status. The device's name, UID and latency are read once for each device, but on the main thread when the output changes during playback.
5. **Move what can wait.** The standard menus aren't needed before the first click or key, and a service not before its first use.
6. **State what is left.** The manual says why a first mount takes longer than a later one, beside its target.

## Performance

- **What can grow:** the kinds of view on the first page, the entries of its menus and the views themselves. The time before the first turn must not depend on the page.
- **Record:** the second start of Counter, the starter and Mandelbrot, once before and once after each step.
- **Expected cost:** the same work counts as today, because no step changes what is made. Only when it runs changes. Without a recording, the start does no more than one check for each new view.
- **Look for:** work before the first window is drawn that no part of it shows, and a kind of view whose first use costs much more than its second.
- **Queries:** `launch` for the parts, `findings` for the mount and `syncs` for native work.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance criteria

- `launch` accounts for the time from the start of the process until the first window is drawn, without a gap.
- No part that `launch` names can run later, or the plan's reason why not is in the manual.
- An app that reloads, and one that isn't recorded, record no start.
