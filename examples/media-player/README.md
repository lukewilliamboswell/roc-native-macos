# Music

Music plays local songs, draws a visualizer and follows timed lyrics.
Press Command-O or drop songs onto the visualizer. The next launch still has them. Space plays or pauses and Left or Right
skips five seconds when the focused control has no use for the key.
Command-L toggles lyrics and Command-T starts the picture sync test.
Control-click a queue entry for Play and Remove from Queue. In the preset
editor, use Add Layer to choose a new layer kind. Music gets your files under
[`Grants.files`](https://lukewilliamboswell.github.io/roc-native-macos/grants.html#select-grants).

![Music running](https://raw.githubusercontent.com/lukewilliamboswell/roc-native-macos/main/docs/images/media-player.png)

Run these commands from your new app directory.

```sh
roc run macos run
roc run macos test
roc run macos star --check
roc run macos star --growth
```

Start in `src/main.roc` for the module map. Change the window in
`src/Player.roc`, shared decisions in `src/Store.roc`, or pure rules in
`logic/`. Follow [Get started](https://lukewilliamboswell.github.io/roc-native-macos/get-started.html#work-on-the-starter)
to make and test your first change. The [tutorial source](https://github.com/lukewilliamboswell/roc-native-macos/blob/main/docs/get-started.adoc)
includes the links to the checked examples. See
[Test an app](https://lukewilliamboswell.github.io/roc-native-macos/test.html)
to replay a failing lyrics input and read the parser's growth report.

See [Ask before a destructive action](https://lukewilliamboswell.github.io/roc-native-macos/windows.html#ask-before-a-destructive-action)
for the alerts that confirm Clear Queue and Delete. See
[Ask before closing with unsaved work](https://lukewilliamboswell.github.io/roc-native-macos/windows.html#ask-before-closing-with-unsaved-work)
for the preset editor's Save, Don't Save and Cancel choices.

The bundled song is *Polymorphic Defunctionalization Through Lambda Set
Specialization* by Luke Boswell. Keep its [credits](assets/CREDITS.md)
with it.

Enter full screen to give the visualizer and lyrics the whole window.
See [Change the layout in full screen](https://lukewilliamboswell.github.io/roc-native-macos/windows.html#full-screen-layout).
