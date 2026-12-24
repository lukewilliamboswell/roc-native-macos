# Stopwatch

Time an activity and compare its laps in a list and a chart, or switch to Timer for a countdown.
Choose a preset or enter minutes and seconds. The countdown keeps running
while you use the stopwatch, and a notification says when the time is up.
Space activates the focused button, and Return operates the clock. L records a lap and Esc resets a stopped clock. The time
is in the menu bar too, with a menu of the stopwatch's commands. The app has no
Dock icon and stays in the menu bar when you close its window. *Show Stopwatch*
in that menu, or opening the app again, brings the window back. *Quit Stopwatch*
there ends the app.

![Stopwatch showing three laps as bars and in a list with Fastest and Slowest labels](https://raw.githubusercontent.com/lukewilliamboswell/roc-native-macos/main/docs/images/stopwatch.png)

Follow [Get started](https://lukewilliamboswell.github.io/roc-native-macos/get-started.html#get-started)
to install Roc and the tool. Run these commands from `examples/stopwatch`
in the extracted examples archive.

```sh
roc run macos run
roc run macos test
```

[Run something on a timer](https://lukewilliamboswell.github.io/roc-native-macos/background.html#run-on-a-timer)
explains how the intervals and countdown state work.

[Show state in the menu bar](https://lukewilliamboswell.github.io/roc-native-macos/desktop.html#show-state-in-the-menu-bar)
explains the stopwatch's item in the menu bar.

[Live in the menu bar without a Dock icon](https://lukewilliamboswell.github.io/roc-native-macos/desktop.html#without-a-dock-icon)
explains how the app goes on without a window.

[Use your own font](https://lukewilliamboswell.github.io/roc-native-macos/files.html#use-your-own-font)
shows how to ship a font like the IBM Plex Mono Medium face used for the
clock and lap times.
