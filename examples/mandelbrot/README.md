# Mandelbrot

Explore the Mandelbrot set. A coarse picture comes at once and sharpens while you
look. Drag or scroll to pan, pinch to zoom, and click a place to bring it to the centre.
The View menu and the arrow, + and − keys do the same, and Command-0 returns Home.
Raise the detail to trace finer structures. The app remembers your last view.

![Mandelbrot showing Seahorse Valley](https://raw.githubusercontent.com/lukewilliamboswell/roc-native-macos/main/docs/images/mandelbrot.png)

[Install the tool](https://lukewilliamboswell.github.io/roc-native-macos/get-started.html),
then run these commands from the extracted examples archive.

```sh
cd examples/mandelbrot
roc run macos run
roc run macos test
roc run macos star
```

[Show a result while it is worked out](https://lukewilliamboswell.github.io/roc-native-macos/background.html#show-a-result-while-it-is-worked-out)

One stream draws the coarse picture, and then one stream for each of the five layers
sharpens it. With a stream for each of the 20 bands, the first bands would be sharp
while the last ones are still blank, because only a few streams run at once. A last
stream draws a coarse backdrop of all that is near, so a click, a drag or a zoom out has
something to show at the sides.

Enter full screen to hide the control strip. The keyboard shortcuts still work.
See [Change the layout in full screen](https://lukewilliamboswell.github.io/roc-native-macos/windows.html#full-screen-layout).

The plot reaches behind the title bar. The controls sit below the picture.
See [Run a picture under the title bar](https://lukewilliamboswell.github.io/roc-native-macos/windows.html#picture-under-title-bar).
